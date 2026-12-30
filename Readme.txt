1. sudo apt update

2.sudo apt install -y git

3.git clone  --depth 1 --branch v1.0.0 https://gitee.com/AlanineKong/pve-vdiclient.git

4. cd pve-vdiclient 
   sudo ./linux/SdmuDesk-Linux-Setup.run

5. 第3步出错
 
6. apt-cache policy dbus-daemon dbus-x11
   apt-mark showhold

7.VER="$(dpkg-query -W -f='${Version}' dbus-daemon)"
   echo "dbus-daemon current: $VER"
   apt-get install -y "dbus-x11=${VER}"

8. sudo ./linux/SdmuDesk-Linux-Setup.run