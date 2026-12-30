/*
 * SdmuDesk for Linux - native GTK3 selection page for PVE SPICE VMs.
 *
 * Counterpart of windows/SdmuDesk.cs:
 *   - scans the targets directory (*.ini files; file name = card label, full config)
 *   - one card per VM; click asks PVE for a SPICE ticket and opens remote-viewer
 *   - remote-viewer exit returns to the selection page; F5 reloads targets
 *   - bottom-right: shutdown thin client / exit (returns to the startx desktop)
 *
 * Build (Debian 12/13):
 *   gcc -O2 -Wall -Wextra -o sdmudesk sdmudesk.c \
 *       $(pkg-config --cflags --libs gtk+-3.0 libcurl json-glib-1.0)
 *
 * Runtime dependencies: libgtk-3-0, libcurl4, libjson-glib-1.0-0, virt-viewer,
 * fonts-wqy-zenhei.  The deploy script installs the -dev packages and compiles
 * on the target, so no binary built against a newer glibc is shipped.
 */
#define _GNU_SOURCE
#include <gtk/gtk.h>
#include <gio/gio.h>
#include <curl/curl.h>
#include <json-glib/json-glib.h>
#include <pango/pangocairo.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

#define MAX_PAIRS 96
#define CARD_WIDTH 340
#define CARD_HEIGHT 190
#define MAX_ERRORS_SHOWN 4

typedef struct {
    char *key;
    char *value;
} Pair;

typedef struct {
    char *host;
    int port;
    char *user;
    char *auth_backend;
    char *token_name;
    char *token_value;
    int auto_vmid;
    gboolean kiosk;
    gboolean fullscreen;
    gboolean viewer_kiosk;
    gboolean inidebug;
    gboolean tls_verify;
    Pair redirect[MAX_PAIRS];
    int n_redirect;
    Pair additional[MAX_PAIRS];
    int n_additional;
} TargetConfig;

typedef struct {
    char *name;
    char *path;
    TargetConfig cfg;
} Target;

typedef struct {
    GtkWidget *window;
    GtkWidget *scroll;
    GtkWidget *status;
    GtkWidget *btn_shutdown;
    GtkWidget *btn_exit;
    char *target_dir;
    GPtrArray *targets; /* Target* */
    GPtrArray *errors;  /* char* */
    gboolean opt_kiosk;
    gboolean opt_fullscreen;
    gboolean busy;
    char *active_name;
    char *active_vv;
    int win_w;
    int win_h;
    int lock_fd;
} App;

static void render_targets(App *app);

/* ---------- small helpers ---------- */

static const char *log_path(void)
{
    static char *path = NULL;
    if (!path) {
        const char *env = g_getenv("SDMUDESK_LOG");
        if (env && *env) {
            path = g_strdup(env);
        } else {
            path = g_build_filename(g_get_home_dir(), "sdmudesk.log", NULL);
        }
    }
    return path;
}

static void log_msg(const char *fmt, ...)
{
    va_list ap;
    char ts[32];
    time_t now = time(NULL);
    struct tm tmv;
    localtime_r(&now, &tmv);
    strftime(ts, sizeof(ts), "%Y-%m-%d %H:%M:%S", &tmv);
    va_start(ap, fmt);
    char *msg = g_strdup_vprintf(fmt, ap);
    va_end(ap);
    FILE *fp = fopen(log_path(), "a");
    if (fp) {
        fprintf(fp, "%s %s\n", ts, msg);
        fclose(fp);
    }
    g_free(msg);
}

static int acquire_instance_lock(void)
{
    const char *base = g_get_user_runtime_dir();
    char *lock_path = NULL;
    if (base && *base && g_file_test(base, G_FILE_TEST_IS_DIR)) {
        lock_path = g_build_filename(base, "sdmudesk.lock", NULL);
    } else {
        lock_path = g_strdup_printf("/tmp/sdmudesk-%lu.lock", (unsigned long)getuid());
    }
    int fd = open(lock_path, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
    if (fd < 0) {
        log_msg("lock open failed (%s): %s", lock_path, g_strerror(errno));
        g_free(lock_path);
        return -2;
    }
    if (flock(fd, LOCK_EX | LOCK_NB) != 0) {
        if (errno == EWOULDBLOCK || errno == EAGAIN) {
            log_msg("already running (lock held: %s)", lock_path);
            close(fd);
            g_free(lock_path);
            return -1;
        }
        log_msg("flock failed (%s): %s", lock_path, g_strerror(errno));
        close(fd);
        g_free(lock_path);
        return -2;
    }
    g_free(lock_path);
    return fd;
}

static gboolean parse_bool(const char *value, gboolean fallback)
{
    if (!value) {
        return fallback;
    }
    if (!g_ascii_strcasecmp(value, "true") || !strcmp(value, "1") ||
        !g_ascii_strcasecmp(value, "yes") || !g_ascii_strcasecmp(value, "on")) {
        return TRUE;
    }
    if (!g_ascii_strcasecmp(value, "false") || !strcmp(value, "0") ||
        !g_ascii_strcasecmp(value, "no") || !g_ascii_strcasecmp(value, "off")) {
        return FALSE;
    }
    return fallback;
}

static void pair_set(Pair *arr, int *count, const char *key, const char *value)
{
    int i;
    for (i = 0; i < *count; i++) {
        if (!strcmp(arr[i].key, key)) {
            g_free(arr[i].value);
            arr[i].value = g_strdup(value);
            return;
        }
    }
    if (*count >= MAX_PAIRS) {
        return;
    }
    arr[*count].key = g_strdup(key);
    arr[*count].value = g_strdup(value);
    (*count)++;
}

static void pairs_clear(Pair *arr, int *count)
{
    int i;
    for (i = 0; i < *count; i++) {
        g_free(arr[i].key);
        g_free(arr[i].value);
    }
    *count = 0;
}

static void config_clear(TargetConfig *cfg)
{
    g_free(cfg->host);
    g_free(cfg->user);
    g_free(cfg->auth_backend);
    g_free(cfg->token_name);
    g_free(cfg->token_value);
    pairs_clear(cfg->redirect, &cfg->n_redirect);
    pairs_clear(cfg->additional, &cfg->n_additional);
    memset(cfg, 0, sizeof(*cfg));
}

static void target_free(gpointer data)
{
    Target *t = data;
    if (!t) {
        return;
    }
    g_free(t->name);
    g_free(t->path);
    config_clear(&t->cfg);
    g_free(t);
}

/* ---------- targets INI parsing ---------- */

static gboolean load_target_config(const char *path, TargetConfig *cfg, GError **error)
{
    GError *local = NULL;
    gchar *raw = NULL;
    gsize raw_len = 0;
    gboolean ok = FALSE;

    memset(cfg, 0, sizeof(*cfg));
    cfg->port = 8006;
    cfg->user = g_strdup("root");
    cfg->auth_backend = g_strdup("pam");
    cfg->kiosk = TRUE;
    cfg->fullscreen = TRUE;

    if (!g_file_get_contents(path, &raw, &raw_len, &local)) {
        config_clear(cfg);
        g_propagate_error(error, local);
        return FALSE;
    }
    const char *text = raw;
    if (raw_len >= 3 && (unsigned char)raw[0] == 0xEF && (unsigned char)raw[1] == 0xBB &&
        (unsigned char)raw[2] == 0xBF) {
        text = raw + 3;
    }
    gchar **lines = g_strsplit(text, "\n", -1);
    char section[64] = "";
    int i;

    for (i = 0; lines[i]; i++) {
        g_strstrip(lines[i]);
        if (lines[i][0] == '\0' || lines[i][0] == '#' || lines[i][0] == ';') {
            continue;
        }
        if (lines[i][0] == '[') {
            char *end = strchr(lines[i], ']');
            if (end) {
                *end = '\0';
                g_strlcpy(section, lines[i] + 1, sizeof(section));
                g_strstrip(section);
            }
            continue;
        }
        char *eq = strchr(lines[i], '=');
        if (!eq) {
            continue;
        }
        *eq = '\0';
        char *key = g_strstrip(lines[i]);
        char *val = g_strstrip(eq + 1);
        if (!g_ascii_strcasecmp(section, "General")) {
            if (!g_ascii_strcasecmp(key, "kiosk")) {
                cfg->kiosk = parse_bool(val, cfg->kiosk);
            } else if (!g_ascii_strcasecmp(key, "fullscreen")) {
                cfg->fullscreen = parse_bool(val, cfg->fullscreen);
            } else if (!g_ascii_strcasecmp(key, "viewer_kiosk")) {
                cfg->viewer_kiosk = parse_bool(val, cfg->viewer_kiosk);
            } else if (!g_ascii_strcasecmp(key, "inidebug")) {
                cfg->inidebug = parse_bool(val, cfg->inidebug);
            }
        } else if (!g_ascii_strcasecmp(section, "Hosts.PVE")) {
            if (!g_ascii_strcasecmp(key, "user")) {
                g_free(cfg->user);
                cfg->user = g_strdup(val);
            } else if (!g_ascii_strcasecmp(key, "auth_backend")) {
                g_free(cfg->auth_backend);
                cfg->auth_backend = g_strdup(val);
            } else if (!g_ascii_strcasecmp(key, "token_name")) {
                g_free(cfg->token_name);
                cfg->token_name = g_strdup(val);
            } else if (!g_ascii_strcasecmp(key, "token_value")) {
                g_free(cfg->token_value);
                cfg->token_value = g_strdup(val);
            } else if (!g_ascii_strcasecmp(key, "auto_vmid")) {
                cfg->auto_vmid = atoi(val);
            } else if (!g_ascii_strcasecmp(key, "tls_verify")) {
                cfg->tls_verify = parse_bool(val, cfg->tls_verify);
            }
        } else if (!g_ascii_strcasecmp(section, "SpiceProxyRedirect")) {
            char *low = g_ascii_strdown(key, -1);
            pair_set(cfg->redirect, &cfg->n_redirect, low, val);
            g_free(low);
        } else if (!g_ascii_strcasecmp(section, "AdditionalParameters")) {
            char *lowkey = g_ascii_strdown(key, -1);
            if (!g_ascii_strcasecmp(val, "true") || !g_ascii_strcasecmp(val, "yes") ||
                !g_ascii_strcasecmp(val, "on")) {
                pair_set(cfg->additional, &cfg->n_additional, lowkey, "1");
            } else if (!g_ascii_strcasecmp(val, "false") || !g_ascii_strcasecmp(val, "no") ||
                       !g_ascii_strcasecmp(val, "off")) {
                pair_set(cfg->additional, &cfg->n_additional, lowkey, "0");
            } else {
                pair_set(cfg->additional, &cfg->n_additional, lowkey, val);
            }
            g_free(lowkey);
        }
    }
    g_strfreev(lines);

    /* hostpool is multi-line JSON-like text; take the first "host": port. */
    GRegex *re = g_regex_new("\"([0-9A-Za-z.\\-]+)\"\\s*:\\s*(\\d{2,5})", 0, 0, NULL);
    GMatchInfo *match = NULL;
    if (re && g_regex_match(re, text, 0, &match)) {
        char *host = g_match_info_fetch(match, 1);
        char *port = g_match_info_fetch(match, 2);
        g_free(cfg->host);
        cfg->host = host;
        cfg->port = atoi(port);
        g_free(port);
    }
    if (match) {
        g_match_info_free(match);
    }
    if (re) {
        g_regex_unref(re);
    }

    if (!cfg->host || !*cfg->host) {
        g_set_error(&local, g_quark_from_static_string("sdmudesk"), 1,
                    "缺少 [Hosts.PVE] hostpool (\"IP\":端口) / missing hostpool");
    } else if (cfg->port < 1 || cfg->port > 65535) {
        g_set_error(&local, g_quark_from_static_string("sdmudesk"), 1, "端口无效 / invalid port");
    } else if (!cfg->token_name || !*cfg->token_name || !cfg->token_value || !*cfg->token_value) {
        g_set_error(&local, g_quark_from_static_string("sdmudesk"), 1,
                    "缺少 token_name 或 token_value / missing API token");
    } else if (cfg->auto_vmid <= 0) {
        g_set_error(&local, g_quark_from_static_string("sdmudesk"), 1,
                    "auto_vmid 必须是数字 / auto_vmid must be numeric");
    } else if (!cfg->user || !*cfg->user) {
        g_set_error(&local, g_quark_from_static_string("sdmudesk"), 1, "user 为空 / empty user");
    } else if (!cfg->auth_backend || !*cfg->auth_backend) {
        g_set_error(&local, g_quark_from_static_string("sdmudesk"), 1, "auth_backend 为空 / empty auth_backend");
    } else {
        ok = TRUE;
    }
    g_free(raw);
    if (!ok) {
        config_clear(cfg);
        g_propagate_error(error, local);
    }
    return ok;
}

static gint cmp_target_names(gconstpointer a, gconstpointer b)
{
    const char *sa = *(const char * const *)a;
    const char *sb = *(const char * const *)b;
    return g_ascii_strcasecmp(sa, sb);
}

static void load_targets(App *app)
{
    g_ptr_array_set_size(app->targets, 0);
    g_ptr_array_set_size(app->errors, 0);
    GError *err = NULL;
    GDir *dir = g_dir_open(app->target_dir, 0, &err);
    if (!dir) {
        char *msg = g_strdup_printf("无法读取 targets 文件夹 %s: %s", app->target_dir, err->message);
        g_ptr_array_add(app->errors, msg);
        log_msg("%s", msg);
        g_clear_error(&err);
        return;
    }
    GPtrArray *names = g_ptr_array_new_with_free_func(g_free);
    const char *entry;
    while ((entry = g_dir_read_name(dir)) != NULL) {
        gsize len = strlen(entry);
        if (len > 4 && !g_ascii_strcasecmp(entry + len - 4, ".ini")) {
            g_ptr_array_add(names, g_strdup(entry));
        }
    }
    g_dir_close(dir);
    g_ptr_array_sort(names, cmp_target_names);

    for (guint i = 0; i < names->len; i++) {
        const char *name = g_ptr_array_index(names, i);
        char *path = g_build_filename(app->target_dir, name, NULL);
        TargetConfig cfg;
        GError *cerr = NULL;
        if (!load_target_config(path, &cfg, &cerr)) {
            char *msg = g_strdup_printf("%s: %s", name, cerr ? cerr->message : "invalid config");
            g_ptr_array_add(app->errors, msg);
            log_msg("skip %s", msg);
            g_clear_error(&cerr);
            g_free(path);
            continue;
        }
        Target *t = g_new0(Target, 1);
        t->name = g_strndup(name, strlen(name) - 4);
        t->path = path;
        t->cfg = cfg;
        g_ptr_array_add(app->targets, t);
    }
    g_ptr_array_free(names, TRUE);

    if (app->targets->len > 0) {
        Target *first = g_ptr_array_index(app->targets, 0);
        app->opt_kiosk = first->cfg.kiosk;
        app->opt_fullscreen = first->cfg.fullscreen;
    }
}

static char *resolve_target_dir(void)
{
    const char *env = g_getenv("SDMUDESK_TARGETS");
    if (env && *env) {
        return g_strdup(env);
    }
    char exe[PATH_MAX];
    ssize_t n = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
    if (n > 0) {
        exe[n] = '\0';
        char *dir = g_path_get_dirname(exe);
        char *candidate = g_build_filename(dir, "targets", NULL);
        g_free(dir);
        if (g_file_test(candidate, G_FILE_TEST_IS_DIR)) {
            return candidate;
        }
        g_free(candidate);
    }
    return g_strdup("/opt/sdmudesk/targets");
}

/* ---------- PVE API ---------- */

typedef struct {
    GString *body;
} CurlSink;

static size_t curl_write_cb(char *ptr, size_t size, size_t nmemb, void *userdata)
{
    size_t n = size * nmemb;
    g_string_append_len(((CurlSink *)userdata)->body, ptr, (gssize)n);
    return n;
}

static JsonNode *pve_request(const TargetConfig *cfg, const char *path, gboolean post, GError **error)
{
    CURL *curl = curl_easy_init();
    if (!curl) {
        g_set_error(error, g_quark_from_static_string("sdmudesk"), 1, "curl init failed");
        return NULL;
    }
    char *url = g_strdup_printf("https://%s:%d/api2/json%s", cfg->host, cfg->port, path);
    char *auth = g_strdup_printf("PVEAPIToken=%s@%s!%s=%s", cfg->user, cfg->auth_backend,
                                 cfg->token_name, cfg->token_value);
    char *auth_header = g_strdup_printf("Authorization: %s", auth);
    struct curl_slist *headers = NULL;
    headers = curl_slist_append(headers, auth_header);
    if (post) {
        headers = curl_slist_append(headers, "Content-Type: application/x-www-form-urlencoded");
    }
    CurlSink sink = { g_string_new(NULL) };

    curl_easy_setopt(curl, CURLOPT_URL, url);
    curl_easy_setopt(curl, CURLOPT_HTTPHEADER, headers);
    curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, curl_write_cb);
    curl_easy_setopt(curl, CURLOPT_WRITEDATA, &sink);
    curl_easy_setopt(curl, CURLOPT_TIMEOUT, 15L);
    curl_easy_setopt(curl, CURLOPT_CONNECTTIMEOUT, 8L);
    curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(curl, CURLOPT_FOLLOWLOCATION, 0L);
    if (!cfg->tls_verify) {
        curl_easy_setopt(curl, CURLOPT_SSL_VERIFYPEER, 0L);
        curl_easy_setopt(curl, CURLOPT_SSL_VERIFYHOST, 0L);
    }
    if (post) {
        curl_easy_setopt(curl, CURLOPT_POST, 1L);
        curl_easy_setopt(curl, CURLOPT_POSTFIELDS, "");
    }
    CURLcode rc = curl_easy_perform(curl);
    long code = 0;
    curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &code);
    curl_slist_free_all(headers);
    curl_easy_cleanup(curl);
    g_free(auth_header);
    g_free(auth);
    g_free(url);

    JsonNode *data = NULL;
    if (rc != CURLE_OK) {
        g_set_error(error, g_quark_from_static_string("sdmudesk"), 1,
                    "无法连接 PVE %s:%d: %s", cfg->host, cfg->port, curl_easy_strerror(rc));
        goto done;
    }
    if (code < 200 || code >= 300) {
        char *snippet = g_strndup(sink.body->str ? sink.body->str : "", 160);
        g_strstrip(snippet);
        g_set_error(error, g_quark_from_static_string("sdmudesk"), 1,
                    "PVE API %s -> HTTP %ld %s", path, code, snippet);
        g_free(snippet);
        goto done;
    }
    JsonParser *parser = json_parser_new();
    GError *jerr = NULL;
    if (!json_parser_load_from_data(parser, sink.body->str, (gssize)sink.body->len, &jerr)) {
        g_set_error(error, g_quark_from_static_string("sdmudesk"), 1,
                    "PVE 返回无法解析: %s", jerr ? jerr->message : "invalid JSON");
        g_clear_error(&jerr);
        g_object_unref(parser);
        goto done;
    }
    JsonNode *root = json_parser_get_root(parser);
    if (!root || !JSON_NODE_HOLDS_OBJECT(root)) {
        g_set_error(error, g_quark_from_static_string("sdmudesk"), 1, "PVE 返回缺少 JSON 对象");
        g_object_unref(parser);
        goto done;
    }
    JsonObject *obj = json_node_get_object(root);
    if (!json_object_has_member(obj, "data")) {
        g_set_error(error, g_quark_from_static_string("sdmudesk"), 1, "PVE 返回缺少 data");
        g_object_unref(parser);
        goto done;
    }
    data = json_node_copy(json_object_get_member(obj, "data"));
    g_object_unref(parser);

done:
    g_string_free(sink.body, TRUE);
    return data;
}

static char *json_obj_to_string(JsonObject *obj, const char *key)
{
    if (!json_object_has_member(obj, key)) {
        return NULL;
    }
    JsonNode *node = json_object_get_member(obj, key);
    if (!JSON_NODE_HOLDS_VALUE(node)) {
        return NULL;
    }
    GType type = json_node_get_value_type(node);
    if (type == G_TYPE_STRING) {
        return g_strdup(json_node_get_string(node));
    }
    if (type == G_TYPE_INT64) {
        return g_strdup_printf("%" G_GINT64_FORMAT, json_node_get_int(node));
    }
    if (type == G_TYPE_BOOLEAN) {
        return g_strdup(json_node_get_boolean(node) ? "true" : "false");
    }
    if (type == G_TYPE_DOUBLE) {
        return g_strdup_printf("%g", json_node_get_double(node));
    }
    return NULL;
}

static gboolean find_vm_node(const TargetConfig *cfg, char **node_out, GError **error)
{
    GError *err = NULL;
    JsonNode *nodes = pve_request(cfg, "/nodes", FALSE, &err);
    if (!nodes) {
        g_propagate_error(error, err);
        return FALSE;
    }
    if (!JSON_NODE_HOLDS_ARRAY(nodes)) {
        g_set_error(error, g_quark_from_static_string("sdmudesk"), 1, "PVE /nodes 返回格式异常");
        json_node_unref(nodes);
        return FALSE;
    }
    JsonArray *arr = json_node_get_array(nodes);
    guint n = json_array_get_length(arr);
    char *last_error = NULL;
    gboolean found = FALSE;

    for (guint i = 0; i < n && !found; i++) {
        JsonNode *el = json_array_get_element(arr, i);
        if (!JSON_NODE_HOLDS_OBJECT(el)) {
            continue;
        }
        char *name = json_obj_to_string(json_node_get_object(el), "node");
        if (!name) {
            continue;
        }
        char *esc = g_uri_escape_string(name, NULL, TRUE);
        char *path = g_strdup_printf("/nodes/%s/qemu", esc);
        GError *verr = NULL;
        JsonNode *vms = pve_request(cfg, path, FALSE, &verr);
        g_free(path);
        g_free(esc);
        if (!vms) {
            g_free(last_error);
            last_error = g_strdup(verr ? verr->message : "node query failed");
            g_clear_error(&verr);
            g_free(name);
            continue;
        }
        if (JSON_NODE_HOLDS_ARRAY(vms)) {
            JsonArray *va = json_node_get_array(vms);
            for (guint j = 0; j < json_array_get_length(va); j++) {
                JsonNode *v = json_array_get_element(va, j);
                if (!JSON_NODE_HOLDS_OBJECT(v)) {
                    continue;
                }
                JsonObject *vo = json_node_get_object(v);
                char *vmid_s = json_obj_to_string(vo, "vmid");
                if (vmid_s) {
                    int vmid_val = atoi(vmid_s);
                    g_free(vmid_s);
                    if (vmid_val == cfg->auto_vmid) {
                        *node_out = g_strdup(name);
                        found = TRUE;
                        break;
                    }
                }
            }
        }
        json_node_unref(vms);
        g_free(name);
    }
    json_node_unref(nodes);
    if (!found) {
        if (last_error) {
            g_set_error(error, g_quark_from_static_string("sdmudesk"), 1,
                        "找不到 VM %d（%s）", cfg->auto_vmid, last_error);
        } else {
            g_set_error(error, g_quark_from_static_string("sdmudesk"), 1,
                        "PVE 上找不到 VMID %d，请检查 auto_vmid 或 Token 权限", cfg->auto_vmid);
        }
    }
    g_free(last_error);
    return found;
}

/* ---------- network probing and proxy rewrite ---------- */

static gboolean tcp_alive(const char *host, int port, guint timeout_sec)
{
    if (!host || !*host || port <= 0) {
        return FALSE;
    }
    GSocketClient *client = g_socket_client_new();
    g_socket_client_set_timeout(client, timeout_sec);
    GError *err = NULL;
    GSocketConnection *conn = g_socket_client_connect_to_host(client, host, (guint16)port, NULL, &err);
    gboolean ok = (conn != NULL);
    if (conn) {
        g_object_unref(conn);
    }
    if (err) {
        g_error_free(err);
    }
    g_object_unref(client);
    return ok;
}

static gboolean looks_like_ip(const char *host)
{
    int parts = 0;
    const char *p = host;
    while (parts < 4) {
        if (!g_ascii_isdigit(*p)) {
            return FALSE;
        }
        int value = 0;
        while (g_ascii_isdigit(*p)) {
            value = value * 10 + (*p - '0');
            p++;
        }
        if (value > 255) {
            return FALSE;
        }
        parts++;
        if (parts < 4) {
            if (*p != '.') {
                return FALSE;
            }
            p++;
        }
    }
    return *p == '\0';
}

static void split_hostport(const char *value, char **host_out, int *port_out)
{
    const char *s = value;
    const char *scheme = strstr(s, "://");
    if (scheme) {
        s = scheme + 3;
    }
    while (*s == '/') {
        s++;
    }
    char *copy = g_strdup(s);
    gsize len = strlen(copy);
    while (len > 0 && copy[len - 1] == '/') {
        copy[--len] = '\0';
    }
    char *colon = strchr(copy, ':');
    if (colon) {
        *colon = '\0';
        *port_out = atoi(colon + 1);
    } else {
        *port_out = 0;
    }
    *host_out = copy;
}

static char *rewrite_proxy(const char *raw, const TargetConfig *cfg)
{
    gboolean has_scheme = (g_ascii_strncasecmp(raw, "http://", 7) == 0);
    const char *bare = has_scheme ? raw + 7 : raw;
    char *key = g_ascii_strdown(bare, -1);
    gsize klen = strlen(key);
    while (klen > 0 && key[klen - 1] == '/') {
        key[--klen] = '\0';
    }
    for (int i = 0; i < cfg->n_redirect; i++) {
        if (!strcmp(cfg->redirect[i].key, key)) {
            char *result = g_strdup_printf("%s%s", has_scheme ? "http://" : "", cfg->redirect[i].value);
            g_free(key);
            return result;
        }
    }
    g_free(key);

    char *host = NULL;
    int port = 0;
    split_hostport(bare, &host, &port);
    int use_port = port > 0 ? port : 3128;
    char *result = NULL;
    if (!looks_like_ip(host) && cfg->host && *cfg->host) {
        result = g_strdup_printf("http://%s:%d", cfg->host, use_port);
    } else if (looks_like_ip(host) && cfg->host && *cfg->host && strcmp(host, cfg->host) != 0) {
        if (!tcp_alive(host, use_port, 2)) {
            result = g_strdup_printf("http://%s:%d", cfg->host, use_port);
        }
    }
    if (!result) {
        result = g_strdup(raw);
    }
    g_free(host);
    return result;
}

/* ---------- .vv construction ---------- */

static GHashTable *build_viewer_config(const Target *target, const char *node, GError **error)
{
    const TargetConfig *cfg = &target->cfg;
    char *esc = g_uri_escape_string(node, NULL, TRUE);
    char *path = g_strdup_printf("/nodes/%s/qemu/%d/spiceproxy", esc, cfg->auto_vmid);
    GError *err = NULL;
    JsonNode *data = pve_request(cfg, path, TRUE, &err);
    g_free(path);
    g_free(esc);
    if (!data) {
        g_propagate_error(error, err);
        return NULL;
    }
    if (!JSON_NODE_HOLDS_OBJECT(data)) {
        g_set_error(error, g_quark_from_static_string("sdmudesk"), 1, "SPICE 配置返回格式异常");
        json_node_unref(data);
        return NULL;
    }
    GHashTable *vv = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
    JsonObject *obj = json_node_get_object(data);
    GList *members = json_object_get_members(obj);
    for (GList *l = members; l; l = l->next) {
        const char *key = l->data;
        char *val = json_obj_to_string(obj, key);
        if (!val) {
            continue;
        }
        if (!strcmp(key, "proxy")) {
            char *mapped = rewrite_proxy(val, cfg);
            g_free(val);
            val = mapped;
        }
        g_hash_table_replace(vv, g_strdup(key), val);
    }
    g_list_free(members);
    json_node_unref(data);

    if (!g_hash_table_contains(vv, "enable-usbredir")) {
        g_hash_table_replace(vv, g_strdup("enable-usbredir"), g_strdup("0"));
    }
    for (int i = 0; i < cfg->n_additional; i++) {
        g_hash_table_replace(vv, g_strdup(cfg->additional[i].key), g_strdup(cfg->additional[i].value));
    }

    const char *proxy = g_hash_table_lookup(vv, "proxy");
    if (proxy && *proxy) {
        char *phost = NULL;
        int pport = 0;
        split_hostport(proxy, &phost, &pport);
        int port = pport > 0 ? pport : 3128;
        if (!tcp_alive(phost, port, 3)) {
            g_set_error(error, g_quark_from_static_string("sdmudesk"), 1,
                        "无法连接 SPICE 代理 %s:%d\n请检查 3128 端口、[SpiceProxyRedirect] 或 MTU 1400。",
                        phost, port);
            g_free(phost);
            g_hash_table_destroy(vv);
            return NULL;
        }
        g_free(phost);
    } else {
        const char *dhost = g_hash_table_lookup(vv, "host");
        const char *port_s = g_hash_table_lookup(vv, "port");
        if (!port_s) {
            port_s = g_hash_table_lookup(vv, "tls-port");
        }
        int dport = port_s ? atoi(port_s) : 0;
        if (dhost && dport > 0 && !g_str_has_prefix(dhost, "pvespiceproxy:") &&
            !tcp_alive(dhost, dport, 3)) {
            g_set_error(error, g_quark_from_static_string("sdmudesk"), 1,
                        "无法连接 SPICE 主机 %s:%d\n请检查虚拟机 SPICE 端口或防火墙。", dhost, dport);
            g_hash_table_destroy(vv);
            return NULL;
        }
    }
    return vv;
}

static char *write_vv_file(GHashTable *vv, GError **error)
{
    gchar *path = NULL;
    gint fd = g_file_open_tmp("sdmudesk_XXXXXX.vv", &path, error);
    if (fd < 0) {
        return NULL;
    }
    GString *text = g_string_new("[virt-viewer]\ntype=spice\n");
    GHashTableIter iter;
    gpointer key, value;
    g_hash_table_iter_init(&iter, vv);
    while (g_hash_table_iter_next(&iter, &key, &value)) {
        g_string_append_printf(text, "%s=%s\n", (char *)key, (char *)value);
    }
    const char *p = text->str;
    gsize left = text->len;
    while (left > 0) {
        ssize_t written = write(fd, p, left);
        if (written < 0) {
            if (errno == EINTR) {
                continue;
            }
            g_set_error(error, g_quark_from_static_string("sdmudesk"), 1, "写 .vv 失败: %s", g_strerror(errno));
            close(fd);
            unlink(path);
            g_free(path);
            g_string_free(text, TRUE);
            return NULL;
        }
        p += written;
        left -= (gsize)written;
    }
    close(fd);
    g_string_free(text, TRUE);
    return path;
}

/* ---------- GTK UI ---------- */

static const char *pick_font_family(void)
{
    static const char *candidates[] = {
        "WenQuanYi Zen Hei", "WenQuanYi Micro Hei", "Noto Sans CJK SC",
        "Source Han Sans SC", "Microsoft YaHei", "DejaVu Sans", NULL
    };
    PangoFontMap *font_map = pango_cairo_font_map_get_default();
    PangoContext *ctx = pango_font_map_create_context(font_map);
    PangoFontFamily **families = NULL;
    int n = 0;
    pango_context_list_families(ctx, &families, &n);
    const char *found = NULL;
    for (int c = 0; candidates[c] && !found; c++) {
        for (int i = 0; i < n; i++) {
            if (!g_ascii_strcasecmp(pango_font_family_get_name(families[i]), candidates[c])) {
                found = candidates[c];
                break;
            }
        }
    }
    g_free(families);
    g_object_unref(ctx);
    return found ? found : "sans-serif";
}

static void install_css(void)
{
    const char *family = pick_font_family();
    char *css = g_strdup_printf(
        "* { font-family: \"%s\"; }\n"
        "window { background-color: #2B3331; }\n"
        "#org { color: #EDEAE3; font-size: 46px; font-weight: bold; }\n"
        "#subtitle { color: #A8B5B0; font-size: 27px; }\n"
        "#status { color: #A8B5B0; font-size: 19px; }\n"
        ".empty-hint { color: #EDEAE3; font-size: 25px; }\n"
        "scrolledwindow, viewport { background-color: #2B3331; border: none; }\n"
        "flowbox { background-color: #2B3331; }\n"
        "flowboxchild { background-color: transparent; padding: 0; }\n"
        "button.target-card { background-color: #3E4C4B; background-image: none;"
        " border: 2px solid #7FA88F; border-radius: 0; box-shadow: none;"
        " text-shadow: none; padding: 0; outline-color: transparent; }\n"
        "button.target-card:hover { background-color: #4E5F5D; }\n"
        "button.target-card:active { background-color: #5A6E6B; }\n"
        ".target-name { color: #EDEAE3; font-size: 24px; font-weight: bold; }\n"
        ".target-vm { color: #D6DED8; font-size: 18px; }\n"
        "button.footer { background-image: none; border: 1px solid #788883;"
        " border-radius: 0; box-shadow: none; text-shadow: none; padding: 8px;"
        " outline-color: transparent; }\n"
        "button.footer-shutdown { background-color: #A65E5E; }\n"
        "button.footer-shutdown:hover { background-color: #B56C6C; }\n"
        "button.footer-exit { background-color: #465452; }\n"
        "button.footer-exit:hover { background-color: #546462; }\n"
        ".footer-label { color: #EDEAE3; font-size: 22px; font-weight: bold; }\n"
        "scrollbar { background-color: #2B3331; border: none; }\n"
        "scrollbar slider { background-color: #566461; min-width: 6px; border-radius: 3px; }\n",
        family);
    GtkCssProvider *provider = gtk_css_provider_new();
    GError *err = NULL;
    gtk_css_provider_load_from_data(provider, css, -1, &err);
    if (err) {
        log_msg("css warning: %s", err->message);
        g_clear_error(&err);
    }
    gtk_style_context_add_provider_for_screen(gdk_screen_get_default(),
                                              GTK_STYLE_PROVIDER(provider),
                                              GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    g_object_unref(provider);
    g_free(css);
}

static void spin_ui(void)
{
    while (gtk_events_pending()) {
        gtk_main_iteration();
    }
}

static void set_status(App *app, const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    char *text = g_strdup_vprintf(fmt, ap);
    va_end(ap);
    gtk_label_set_text(GTK_LABEL(app->status), text);
    g_free(text);
    spin_ui();
}

static void show_message(App *app, GtkMessageType type, const char *title, const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    char *text = g_strdup_vprintf(fmt, ap);
    va_end(ap);
    GtkWidget *dialog = gtk_message_dialog_new(GTK_WINDOW(app->window),
                                               GTK_DIALOG_MODAL | GTK_DIALOG_DESTROY_WITH_PARENT,
                                               type, GTK_BUTTONS_OK, "%s", text);
    gtk_window_set_title(GTK_WINDOW(dialog), title);
    gtk_dialog_run(GTK_DIALOG(dialog));
    gtk_widget_destroy(dialog);
    g_free(text);
}

static gboolean ask_confirm(App *app, const char *title, const char *text)
{
    GtkWidget *dialog = gtk_message_dialog_new(GTK_WINDOW(app->window),
                                               GTK_DIALOG_MODAL | GTK_DIALOG_DESTROY_WITH_PARENT,
                                               GTK_MESSAGE_QUESTION, GTK_BUTTONS_YES_NO, "%s", text);
    gtk_window_set_title(GTK_WINDOW(dialog), title);
    gint response = gtk_dialog_run(GTK_DIALOG(dialog));
    gtk_widget_destroy(dialog);
    return response == GTK_RESPONSE_YES;
}

static void do_exit(App *app)
{
    (void)app;
    log_msg("exit requested");
    gtk_main_quit();
}

static void on_exit_clicked(GtkButton *button, gpointer data)
{
    (void)button;
    App *app = data;
    if (app->busy) {
        return;
    }
    if (!ask_confirm(app, "退出", "退出选择页？\n退出后回到 startx 桌面；再次双击桌面 SdmuDesk 图标即可进入。")) {
        return;
    }
    do_exit(app);
}

static gboolean spawn_and_check(gchar **argv)
{
    GError *err = NULL;
    gint status = 0;
    gboolean spawned = g_spawn_sync(NULL, argv, NULL, G_SPAWN_SEARCH_PATH, NULL, NULL,
                                    NULL, NULL, &status, &err);
    if (!spawned) {
        log_msg("spawn %s failed: %s", argv[0], err ? err->message : "unknown");
        g_clear_error(&err);
        return FALSE;
    }
    gboolean ok = FALSE;
#if GLIB_CHECK_VERSION(2, 70, 0)
    ok = g_spawn_check_wait_status(status, &err);
#else
    ok = g_spawn_check_exit_status(status, &err);
#endif
    if (!ok) {
        log_msg("%s exited with error: %s", argv[0], err ? err->message : "unknown");
        g_clear_error(&err);
    }
    return ok;
}

static void on_shutdown_clicked(GtkButton *button, gpointer data)
{
    (void)button;
    App *app = data;
    if (app->busy) {
        return;
    }
    if (!ask_confirm(app, "关闭电脑", "确定关闭这台瘦客户机吗？")) {
        return;
    }
    log_msg("shutdown requested");
    gchar *argv1[] = { "sudo", "-n", "/sbin/poweroff", NULL };
    if (spawn_and_check(argv1)) {
        return;
    }
    gchar *argv2[] = { "sudo", "-n", "/usr/bin/systemctl", "poweroff", NULL };
    if (!spawn_and_check(argv2)) {
        show_message(app, GTK_MESSAGE_ERROR, "关闭电脑",
                     "关机失败：请检查 sudoers 配置（sdmudesk-poweroff）。");
    }
}

static gboolean on_delete_event(GtkWidget *widget, GdkEvent *event, gpointer data)
{
    (void)widget;
    (void)event;
    App *app = data;
    if (app->busy) {
        return TRUE;
    }
    if (!ask_confirm(app, "退出", "退出选择页？\n退出后回到 startx 桌面；再次双击桌面 SdmuDesk 图标即可进入。")) {
        return TRUE;
    }
    do_exit(app);
    return TRUE;
}

static gboolean on_key_press(GtkWidget *widget, GdkEventKey *event, gpointer data)
{
    (void)widget;
    App *app = data;
    if (event->keyval == GDK_KEY_F5) {
        if (!app->busy) {
            load_targets(app);
            render_targets(app);
            gtk_label_set_text(GTK_LABEL(app->status), "配置已重新加载");
        }
        return TRUE;
    }
    if ((event->state & GDK_CONTROL_MASK) && (event->state & GDK_MOD1_MASK) &&
        (event->keyval == GDK_KEY_q || event->keyval == GDK_KEY_Q)) {
        on_exit_clicked(NULL, app);
        return TRUE;
    }
    return FALSE;
}

/* ---------- connection flow ---------- */

static void connect_failed(App *app, const Target *target, const char *message)
{
    app->busy = FALSE;
    set_status(app, "连接失败：%s", target->name);
    log_msg("connect error %s: %s", target->name, message);
    show_message(app, GTK_MESSAGE_ERROR, "SPICE 连接失败", "%s\n\n%s", target->name, message);
}

static void on_viewer_exit(GPid pid, gint status, gpointer data)
{
    App *app = data;
    g_spawn_close_pid(pid);
    char *name = app->active_name;
    app->active_name = NULL;
    if (app->active_vv) {
        unlink(app->active_vv);
        g_free(app->active_vv);
        app->active_vv = NULL;
    }
    app->busy = FALSE;
    int rc = WIFEXITED(status) ? WEXITSTATUS(status) : -1;
    log_msg("spice disconnected %s rc=%d", name ? name : "VM", rc);
    gtk_widget_show(app->window);
    gtk_window_present(GTK_WINDOW(app->window));
    if (app->opt_kiosk || app->opt_fullscreen) {
        gtk_window_fullscreen(GTK_WINDOW(app->window));
        gtk_window_move(GTK_WINDOW(app->window), 0, 0);
    }
    set_status(app, "已断开：%s  （再次点击即可重连）", name ? name : "VM");
    g_free(name);
}

static void launch_viewer(App *app, Target *target, const char *vv_path)
{
    gchar *argv[8];
    int n = 0;
    argv[n++] = "remote-viewer";
    if (target->cfg.viewer_kiosk) {
        argv[n++] = "--kiosk";
        argv[n++] = "--kiosk-quit";
        argv[n++] = "on-disconnect";
    } else {
        argv[n++] = "--full-screen";
    }
    argv[n++] = (gchar *)vv_path;
    argv[n] = NULL;

    GPid pid = 0;
    GError *err = NULL;
    gboolean ok = g_spawn_async(NULL, argv, NULL,
                                G_SPAWN_DO_NOT_REAP_CHILD | G_SPAWN_SEARCH_PATH |
                                G_SPAWN_STDOUT_TO_DEV_NULL | G_SPAWN_STDERR_TO_DEV_NULL,
                                NULL, NULL, &pid, &err);
    if (!ok) {
        char *msg = g_strdup_printf("无法启动 remote-viewer：%s\n请安装 virt-viewer。", err ? err->message : "unknown");
        unlink(vv_path);
        g_clear_error(&err);
        connect_failed(app, target, msg);
        g_free(msg);
        return;
    }
    g_free(app->active_name);
    app->active_name = g_strdup(target->name);
    g_free(app->active_vv);
    app->active_vv = g_strdup(vv_path);
    log_msg("spice connect %s vmid=%d node-ok pid=%d", target->name, target->cfg.auto_vmid, (int)pid);
    gtk_widget_hide(app->window);
    g_child_watch_add(pid, on_viewer_exit, app);
}

static void on_card_clicked(GtkButton *button, gpointer data)
{
    App *app = data;
    Target *target = g_object_get_data(G_OBJECT(button), "target");
    if (!target || app->busy) {
        return;
    }
    app->busy = TRUE;
    set_status(app, "正在连接 PVE：%s ...", target->cfg.host);
    log_msg("connect %s vmid=%d host=%s", target->name, target->cfg.auto_vmid, target->cfg.host);

    GError *err = NULL;
    char *node = NULL;
    if (!find_vm_node(&target->cfg, &node, &err)) {
        connect_failed(app, target, err ? err->message : "unknown");
        g_clear_error(&err);
        return;
    }
    set_status(app, "正在获取 SPICE 配置：%s ...", target->name);
    GHashTable *vv = build_viewer_config(target, node, &err);
    if (!vv) {
        connect_failed(app, target, err ? err->message : "unknown");
        g_clear_error(&err);
        g_free(node);
        return;
    }
    char *path = write_vv_file(vv, &err);
    g_hash_table_destroy(vv);
    if (!path) {
        connect_failed(app, target, err ? err->message : "unknown");
        g_clear_error(&err);
        g_free(node);
        return;
    }
    log_msg("spice ticket ok %s node=%s vmid=%d", target->name, node, target->cfg.auto_vmid);
    g_free(node);
    if (target->cfg.inidebug) {
        gchar *vv_text = NULL;
        if (g_file_get_contents(path, &vv_text, NULL, NULL)) {
            show_message(app, GTK_MESSAGE_INFO, "调试信息",
                         "SPICE 连接参数 (%s):\n\n%s", path, vv_text);
            g_free(vv_text);
        }
    }
    launch_viewer(app, target, path);
    g_free(path);
}

/* ---------- building the page ---------- */

static GtkWidget *make_card(App *app, Target *target)
{
    GtkWidget *button = gtk_button_new();
    GtkStyleContext *ctx = gtk_widget_get_style_context(button);
    gtk_style_context_add_class(ctx, "target-card");
    gtk_button_set_relief(GTK_BUTTON(button), GTK_RELIEF_NONE);
    gtk_widget_set_size_request(button, CARD_WIDTH, CARD_HEIGHT);
    gtk_widget_set_valign(button, GTK_ALIGN_START);
    gtk_widget_set_halign(button, GTK_ALIGN_START);

    GtkWidget *box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    GtkWidget *top = gtk_label_new("");
    gtk_widget_set_vexpand(top, TRUE);
    GtkWidget *name = gtk_label_new(target->name);
    gtk_style_context_add_class(gtk_widget_get_style_context(name), "target-name");
    gtk_label_set_justify(GTK_LABEL(name), GTK_JUSTIFY_CENTER);
    gtk_label_set_line_wrap(GTK_LABEL(name), TRUE);
    gtk_label_set_max_width_chars(GTK_LABEL(name), 12);
    gtk_label_set_xalign(GTK_LABEL(name), 0.5);
    char *vm_text = g_strdup_printf("VM %d", target->cfg.auto_vmid);
    GtkWidget *vm = gtk_label_new(vm_text);
    g_free(vm_text);
    gtk_style_context_add_class(gtk_widget_get_style_context(vm), "target-vm");
    gtk_label_set_xalign(GTK_LABEL(vm), 0.5);
    gtk_widget_set_margin_top(vm, 10);
    GtkWidget *bottom = gtk_label_new("");
    gtk_widget_set_vexpand(bottom, TRUE);

    gtk_box_pack_start(GTK_BOX(box), top, TRUE, TRUE, 0);
    gtk_box_pack_start(GTK_BOX(box), name, FALSE, FALSE, 0);
    gtk_box_pack_start(GTK_BOX(box), vm, FALSE, FALSE, 0);
    gtk_box_pack_start(GTK_BOX(box), bottom, TRUE, TRUE, 0);
    gtk_container_add(GTK_CONTAINER(button), box);
    g_object_set_data(G_OBJECT(button), "target", target);
    g_signal_connect(button, "clicked", G_CALLBACK(on_card_clicked), app);
    return button;
}

static GtkWidget *make_footer_button(const char *label, const char *klass, GCallback cb, App *app)
{
    GtkWidget *button = gtk_button_new_with_label(label);
    GtkStyleContext *ctx = gtk_widget_get_style_context(button);
    gtk_style_context_add_class(ctx, "footer");
    gtk_style_context_add_class(ctx, klass);
    GtkWidget *child = gtk_bin_get_child(GTK_BIN(button));
    if (child) {
        gtk_style_context_add_class(gtk_widget_get_style_context(child), "footer-label");
    }
    g_signal_connect(button, "clicked", cb, app);
    return button;
}

static void render_targets(App *app)
{
    GtkWidget *old = gtk_bin_get_child(GTK_BIN(app->scroll));
    if (old) {
        gtk_widget_destroy(old);
    }
    if (app->targets->len == 0) {
        GString *text = g_string_new("还没有配置远程电脑\n");
        g_string_append_printf(text, "请把 PVE 配置 ini 放进 targets 文件夹：%s\n", app->target_dir);
        g_string_append(text, "每个 ini 是一台电脑，文件名就是卡片上显示的名字；放好后按 F5 刷新");
        if (app->errors->len > 0) {
            g_string_append(text, "\n\n以下配置无效：\n");
            for (guint i = 0; i < app->errors->len && i < MAX_ERRORS_SHOWN; i++) {
                g_string_append_printf(text, "%s\n", (char *)g_ptr_array_index(app->errors, i));
            }
        }
        GtkWidget *label = gtk_label_new(text->str);
        g_string_free(text, TRUE);
        gtk_style_context_add_class(gtk_widget_get_style_context(label), "empty-hint");
        gtk_label_set_xalign(GTK_LABEL(label), 0.0);
        gtk_label_set_yalign(GTK_LABEL(label), 0.0);
        gtk_label_set_line_wrap(GTK_LABEL(label), TRUE);
        gtk_label_set_max_width_chars(GTK_LABEL(label), 88);
        gtk_widget_set_halign(label, GTK_ALIGN_START);
        gtk_widget_set_valign(label, GTK_ALIGN_START);
        gtk_widget_set_margin_start(label, 30);
        gtk_widget_set_margin_end(label, 30);
        gtk_widget_set_margin_top(label, 22);
        gtk_widget_set_margin_bottom(label, 22);
        gtk_container_add(GTK_CONTAINER(app->scroll), label);
        gtk_widget_show_all(label);
        set_status(app, "未配置");
        return;
    }
    GtkWidget *flow = gtk_flow_box_new();
    gtk_flow_box_set_selection_mode(GTK_FLOW_BOX(flow), GTK_SELECTION_NONE);
    gtk_flow_box_set_homogeneous(GTK_FLOW_BOX(flow), TRUE);
    gtk_flow_box_set_max_children_per_line(GTK_FLOW_BOX(flow), 10);
    gtk_flow_box_set_min_children_per_line(GTK_FLOW_BOX(flow), 1);
    gtk_flow_box_set_row_spacing(GTK_FLOW_BOX(flow), 36);
    gtk_flow_box_set_column_spacing(GTK_FLOW_BOX(flow), 36);
    gtk_widget_set_margin_start(flow, 30);
    gtk_widget_set_margin_end(flow, 30);
    gtk_widget_set_margin_top(flow, 12);
    gtk_widget_set_margin_bottom(flow, 12);
    gtk_widget_set_halign(flow, GTK_ALIGN_START);
    gtk_widget_set_valign(flow, GTK_ALIGN_START);
    for (guint i = 0; i < app->targets->len; i++) {
        gtk_container_add(GTK_CONTAINER(flow), make_card(app, g_ptr_array_index(app->targets, i)));
    }
    gtk_container_add(GTK_CONTAINER(app->scroll), flow);
    gtk_widget_show_all(flow);
    if (app->errors->len > 0) {
        set_status(app, "共 %u 台电脑 — 就绪（跳过 %u 个无效配置，详见日志）",
                   app->targets->len, app->errors->len);
    } else {
        set_status(app, "共 %u 台电脑 — 就绪", app->targets->len);
    }
}

static void build_window(App *app)
{
    GdkDisplay *display = gdk_display_get_default();
    GdkMonitor *monitor = gdk_display_get_primary_monitor(display);
    if (!monitor) {
        monitor = gdk_display_get_monitor(display, 0);
    }
    GdkRectangle geo = { 0, 0, 1024, 768 };
    if (monitor) {
        gdk_monitor_get_geometry(monitor, &geo);
    }
    if (geo.width <= 0) geo.width = 1024;
    if (geo.height <= 0) geo.height = 768;
    int sw = geo.width;
    int sh = geo.height;
    app->window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    gtk_window_set_title(GTK_WINDOW(app->window), "山东管理学院 实验实训中心 · 教学桌面");
    gtk_widget_set_name(app->window, "main-window");
    g_signal_connect(app->window, "key-press-event", G_CALLBACK(on_key_press), app);
    g_signal_connect(app->window, "delete-event", G_CALLBACK(on_delete_event), app);

    if (app->opt_kiosk || app->opt_fullscreen) {
        app->win_w = sw;
        app->win_h = sh;
        gtk_window_set_decorated(GTK_WINDOW(app->window), FALSE);
        gtk_window_set_default_size(GTK_WINDOW(app->window), sw, sh);
        gtk_window_move(GTK_WINDOW(app->window), 0, 0);
        gtk_window_fullscreen(GTK_WINDOW(app->window));
    } else {
        int ww = sw - 80;
        int wh = sh - 80;
        if (ww > 1100) ww = 1100;
        if (wh > 720) wh = 720;
        if (ww < 640) ww = 640;
        if (wh < 480) wh = 480;
        app->win_w = ww;
        app->win_h = wh;
        gtk_window_set_default_size(GTK_WINDOW(app->window), ww, wh);
        gtk_window_move(GTK_WINDOW(app->window), (sw - ww) / 2, (sh - wh) / 2);
    }

    GtkWidget *root = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_container_add(GTK_CONTAINER(app->window), root);

    int header_h = (int)(app->win_h * 0.20);
    int footer_h = (int)(app->win_h * 0.14);
    GtkWidget *header = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_widget_set_size_request(header, -1, header_h);
    GtkWidget *org = gtk_label_new("山东管理学院  实验实训中心");
    gtk_widget_set_name(org, "org");
    gtk_label_set_xalign(GTK_LABEL(org), 0.5);
    gtk_widget_set_valign(org, GTK_ALIGN_CENTER);
    gtk_widget_set_size_request(org, -1, (int)(header_h * 0.60));
    gtk_box_pack_start(GTK_BOX(header), org, FALSE, TRUE, 0);
    GtkWidget *subtitle = gtk_label_new("教学桌面 · 点击电脑开始远程");
    gtk_widget_set_name(subtitle, "subtitle");
    gtk_label_set_xalign(GTK_LABEL(subtitle), 0.5);
    gtk_widget_set_valign(subtitle, GTK_ALIGN_CENTER);
    gtk_box_pack_start(GTK_BOX(header), subtitle, TRUE, TRUE, 0);
    gtk_box_pack_start(GTK_BOX(root), header, FALSE, TRUE, 0);

    app->scroll = gtk_scrolled_window_new(NULL, NULL);
    gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(app->scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC);
    gtk_widget_set_vexpand(app->scroll, TRUE);
    gtk_widget_set_hexpand(app->scroll, TRUE);
    gtk_box_pack_start(GTK_BOX(root), app->scroll, TRUE, TRUE, 0);

    GtkWidget *footer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
    gtk_widget_set_size_request(footer, -1, footer_h);
    app->status = gtk_label_new("就绪");
    gtk_widget_set_name(app->status, "status");
    gtk_label_set_xalign(GTK_LABEL(app->status), 0.0);
    gtk_widget_set_valign(app->status, GTK_ALIGN_CENTER);
    gtk_widget_set_margin_start(app->status, 30);
    gtk_box_pack_start(GTK_BOX(footer), app->status, TRUE, TRUE, 0);

    int btn_w = (int)(app->win_w * 0.20);
    int btn_h = (int)(footer_h * 0.58);
    app->btn_shutdown = make_footer_button("关闭电脑", "footer-shutdown", G_CALLBACK(on_shutdown_clicked), app);
    gtk_widget_set_size_request(app->btn_shutdown, btn_w, btn_h);
    gtk_widget_set_valign(app->btn_shutdown, GTK_ALIGN_CENTER);
    gtk_widget_set_margin_start(app->btn_shutdown, 6);
    gtk_widget_set_margin_end(app->btn_shutdown, 6);
    gtk_box_pack_start(GTK_BOX(footer), app->btn_shutdown, FALSE, FALSE, 0);

    app->btn_exit = make_footer_button("退出", "footer-exit", G_CALLBACK(on_exit_clicked), app);
    gtk_widget_set_size_request(app->btn_exit, btn_w, btn_h);
    gtk_widget_set_valign(app->btn_exit, GTK_ALIGN_CENTER);
    gtk_widget_set_margin_start(app->btn_exit, 6);
    gtk_widget_set_margin_end(app->btn_exit, 30);
    gtk_box_pack_start(GTK_BOX(footer), app->btn_exit, FALSE, FALSE, 0);
    gtk_box_pack_start(GTK_BOX(root), footer, FALSE, TRUE, 0);

    install_css();
}

/* ---------- main ---------- */

static void app_clear(App *app)
{
    g_ptr_array_free(app->targets, TRUE);
    g_ptr_array_free(app->errors, TRUE);
    g_free(app->target_dir);
    g_free(app->active_name);
    if (app->active_vv) {
        unlink(app->active_vv);
        g_free(app->active_vv);
    }
    if (app->lock_fd >= 0) {
        close(app->lock_fd);
        app->lock_fd = -1;
    }
}

int main(int argc, char **argv)
{
    App app;
    memset(&app, 0, sizeof(app));
    app.lock_fd = -1;
    app.target_dir = resolve_target_dir();
    app.targets = g_ptr_array_new_with_free_func(target_free);
    app.errors = g_ptr_array_new_with_free_func(g_free);
    app.opt_kiosk = TRUE;
    app.opt_fullscreen = TRUE;
    app.busy = FALSE;
    load_targets(&app);

    if (argc > 1 && !strcmp(argv[1], "--check-targets")) {
        printf("targets dir: %s\n", app.target_dir);
        for (guint i = 0; i < app.targets->len; i++) {
            Target *t = g_ptr_array_index(app.targets, i);
            printf("[OK] %s -> VM %d @ %s:%d\n", t->name, t->cfg.auto_vmid, t->cfg.host, t->cfg.port);
        }
        for (guint i = 0; i < app.errors->len; i++) {
            printf("[WARN] %s\n", (char *)g_ptr_array_index(app.errors, i));
        }
        int rc = app.targets->len > 0 ? 0 : 1;
        app_clear(&app);
        return rc;
    }

    if (argc > 1 && !strcmp(argv[1], "--check-api")) {
        /* Deployment self-check: authenticate, locate every VM and probe the
         * final SPICE proxy. Does not spawn remote-viewer or print secrets. */
        int failures = 0;
        curl_global_init(CURL_GLOBAL_DEFAULT);
        for (guint i = 0; i < app.targets->len; i++) {
            Target *t = g_ptr_array_index(app.targets, i);
            GError *err = NULL;
            char *node = NULL;
            if (!find_vm_node(&t->cfg, &node, &err)) {
                printf("[FAIL] %s: %s\n", t->name, err ? err->message : "unknown");
                g_clear_error(&err);
                failures++;
                continue;
            }
            GHashTable *vv = build_viewer_config(t, node, &err);
            if (!vv) {
                printf("[FAIL] %s: %s\n", t->name, err ? err->message : "unknown");
                g_clear_error(&err);
                failures++;
            } else {
                const char *proxy = g_hash_table_lookup(vv, "proxy");
                printf("[OK] %s -> VM %d @ %s, proxy=%s\n", t->name, t->cfg.auto_vmid, node,
                       proxy ? proxy : "(direct)");
                g_hash_table_destroy(vv);
            }
            g_free(node);
        }
        curl_global_cleanup();
        int rc = (app.targets->len > 0 && failures == 0) ? 0 : 1;
        app_clear(&app);
        return rc;
    }

    if (!gtk_init_check(&argc, &argv)) {
        fprintf(stderr, "SdmuDesk: cannot open display (is DISPLAY set?)\n");
        log_msg("cannot open display");
        app_clear(&app);
        return 1;
    }
    int lock_fd = acquire_instance_lock();
    if (lock_fd == -1) {
        app_clear(&app);
        return 0;
    }
    app.lock_fd = lock_fd;
    curl_global_init(CURL_GLOBAL_DEFAULT);
    build_window(&app);
    render_targets(&app);
    gtk_widget_show_all(app.window);
    log_msg("start, targets=%u, errors=%u, dir=%s", app.targets->len, app.errors->len, app.target_dir);
    gtk_main();
    curl_global_cleanup();
    app_clear(&app);
    return 0;
}
