#!/bin/sh
# Stage APEX shared libraries into /android/apex (host namespace) for pulseaudio/droidmedia
# and copy static connectivity firmware into /lib/firmware.
LXC_PID=$(lxc-info -n android -p -H 2>/dev/null || true)
if [ -n "$LXC_PID" ] && [ -d "/proc/$LXC_PID/root/apex/com.android.i18n/lib64" ]; then
    mkdir -p /android/apex/com.android.i18n/lib64 /android/apex/com.android.runtime/lib64/bionic \
             /android/apex/com.android.media/lib64 /android/apex/com.android.media.swcodec/lib64
    cp -af "/proc/$LXC_PID/root/apex/com.android.i18n/lib64/"* /android/apex/com.android.i18n/lib64/ 2>/dev/null || true
    cp -af "/proc/$LXC_PID/root/apex/com.android.runtime/lib64/bionic/"* /android/apex/com.android.runtime/lib64/bionic/ 2>/dev/null || true
    cp -af "/proc/$LXC_PID/root/apex/com.android.media/lib64/"* /android/apex/com.android.media/lib64/ 2>/dev/null || true
    cp -af "/proc/$LXC_PID/root/apex/com.android.media.swcodec/lib64/"* /android/apex/com.android.media.swcodec/lib64/ 2>/dev/null || true
fi

for f in conninfra.cfg connfem.cfg soc5_0_ram_mcu_1_1_hdr.bin soc5_0_ram_wmmcu_1_1_hdr.bin soc5_0_ram_bt_1_1_hdr.bin WIFI_RAM_CODE_soc5_0_1_1.bin BT_FW.cfg fm_cust.cfg mt6635_fm_v1_coeff.bin mt6635_fm_v1_patch.bin; do
    if [ -e "/android/vendor/firmware/$f" ] && [ ! -f "/lib/firmware/$f" ]; then
        cp -a "/android/vendor/firmware/$f" "/lib/firmware/$f" 2>/dev/null || true
    fi
done

# Signal that APEX libraries are staged (waited on by pulseaudio's
# ExecStartPre so it does not race lxc@android at login).
touch /run/zahedan-apex-ready 2>/dev/null || true

KVER=$(uname -r)
MODDIR="/lib/modules/$KVER"
if [ -d "$MODDIR/extra/vendor/mediatek/kernel_modules/connectivity/wlan" ] && [ ! -e "$MODDIR/updates/wlan_drv_gen4m_6877.ko" ]; then
    mkdir -p "$MODDIR/updates"
    ln -sf "$MODDIR/extra/vendor/mediatek/kernel_modules/connectivity/wlan/core/gen4m/build/connac2x/6877/wlan_drv_gen4m_6877.ko" "$MODDIR/updates/wlan_drv_gen4m_6877.ko" 2>/dev/null || true
    ln -sf "$MODDIR/extra/vendor/mediatek/kernel_modules/connectivity/wlan/adaptor/build/connac2x/wmt_chrdev_wifi_connac2.ko" "$MODDIR/updates/wmt_chrdev_wifi_connac2.ko" 2>/dev/null || true
    depmod -a "$KVER" 2>/dev/null || true
fi
