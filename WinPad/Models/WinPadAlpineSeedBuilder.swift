import Foundation

/// Generates a minimal boot-discovery ISO-9660 + Rock Ridge seed image carrying `winpad.apkovl.tar.gz`.
/// Alpine's `nlplug-findfs` scans all removable media on boot and applies `winpad.apkovl.tar.gz` automatically,
/// which performs an unattended disk installation of Alpine + XFCE4 Desktop + LightDM auto-login.
enum WinPadAlpineSeedBuilder {
    static let seedISOName = "winpad-alpine-seed.iso"
    static let apkovlFileName = "winpad.apkovl.tar.gz"

    @discardableResult
    static func writeDesktopInstallerSeedISO(to destinationURL: URL) throws -> URL {
        let tarData = buildApkovlTar()
        let gzData = try WinPadGzipHelper.gzipData(tarData)
        let isoData = buildISO9660WithRockRidge(fileName: apkovlFileName, fileData: gzData)
        try isoData.write(to: destinationURL, options: .atomic)
        return destinationURL
    }

    // MARK: - Alpine Auto-Desktop Payload (`winpad.apkovl.tar.gz`)

    private static func buildApkovlTar() -> Data {
        var entries: [TarEntry] = []
        let interfacesText = """
        auto lo
        iface lo inet loopback

        auto eth0
        iface eth0 inet dhcp

        """

        let normalizedInterfaces = interfacesText.replacingOccurrences(of: "\r\n", with: "\n")
        let normalizedScript = installerScript.replacingOccurrences(of: "\r\n", with: "\n")

        entries.append(.directory("etc/", mode: 0o755))
        entries.append(.file("etc/.default_boot_services", data: Data(), mode: 0o644))
        entries.append(.directory("etc/network/", mode: 0o755))
        entries.append(.file("etc/network/interfaces", data: Data(normalizedInterfaces.utf8), mode: 0o644))
        entries.append(.directory("etc/runlevels/", mode: 0o755))
        entries.append(.directory("etc/runlevels/boot/", mode: 0o755))
        entries.append(.symlink("etc/runlevels/boot/networking", target: "/etc/init.d/networking"))
        entries.append(.directory("etc/runlevels/default/", mode: 0o755))
        entries.append(.symlink("etc/runlevels/default/local", target: "/etc/init.d/local"))
        entries.append(.directory("etc/local.d/", mode: 0o755))
        entries.append(.file("etc/local.d/10-winpad-desktop.start", data: Data(normalizedScript.utf8), mode: 0o755))

        return buildUSTARTar(entries: entries)
    }

    private static let installerScript: String = #"""
    #!/bin/sh
    # WinPad Unattended Alpine Linux ARM64 -> XFCE Desktop Installer
    # Runs once during live ISO first boot and installs directly onto NVMe UEFI GPT.

    SELF_SCRIPT="/etc/local.d/10-winpad-desktop.start"
    LOG_FILE="/tmp/winpad-install.log"
    MARKER_FILE="/mnt/target/etc/.winpad-desktop-ready"

    # Unlink from live /etc/local.d immediately so setup-disk's lbu overlay never clones this installer to disk.
    rm -f "$SELF_SCRIPT"

    emit_serial() {
        printf "%s\n" "$1" >> "$LOG_FILE"
        if [ -c /dev/ttyAMA0 ]; then
            printf "%s\n" "$1" > /dev/ttyAMA0 2>/dev/null || true
        fi
    }

    emit_progress() {
        PCT="$1"
        MSG="$2"
        emit_serial "[WINPAD_ALPINE] PROGRESS $PCT $MSG"
        if [ -c /dev/tty0 ]; then
            printf "\n\033[1;36m[WinPad %s%%]\033[0m %s\n" "$PCT" "$MSG" > /dev/tty0 2>/dev/null || true
        fi
    }

    fail_installer() {
        REASON="$1"
        emit_serial "[WINPAD_ALPINE] ERROR $REASON"
        if [ -c /dev/tty0 ]; then
            printf "\n\033[1;31m[WinPad Setup Error]\033[0m %s\nSee /tmp/winpad-install.log for details.\n" "$REASON" > /dev/tty0 2>/dev/null || true
        fi
        exit 1
    }

    run_logged() {
        "$@" >> "$LOG_FILE" 2>&1
    }

    emit_progress 5 "Initializing Alpine ARM64 auto-desktop setup..."

    # Wait briefly for NVMe block node.
    TRIES=0
    while [ ! -b /dev/nvme0n1 ] && [ "$TRIES" -lt 20 ]; do
        mdev -s 2>/dev/null || true
        sleep 1
        TRIES=$((TRIES + 1))
    done
    [ -b /dev/nvme0n1 ] || fail_installer "Virtual NVMe disk (/dev/nvme0n1) not detected."

    # Idempotency guard: if NVMe already has completed WinPad desktop, boot directly into it.
    mkdir -p /mnt/check
    for P in /dev/nvme0n1p*; do
        [ -b "$P" ] || continue
        if mount -o ro "$P" /mnt/check 2>/dev/null; then
            if [ -f /mnt/check/etc/.winpad-desktop-ready ]; then
                umount /mnt/check 2>/dev/null || true
                emit_progress 100 "Desktop already installed — rebooting into NVMe system..."
                emit_serial "[WINPAD_ALPINE] READY_FOR_DESKTOP"
                sleep 2
                reboot -f || /sbin/reboot
                exit 0
            fi
            umount /mnt/check 2>/dev/null || true
        fi
    done

    emit_progress 10 "Connecting virtual network (DHCP) & verifying Alpine CDN mirrors..."

    ip link set lo up 2>/dev/null || true
    ip link set eth0 up 2>/dev/null || true
    if ! ip -4 addr show dev eth0 | grep -q "inet "; then
        run_logged udhcpc -i eth0 -n -q -t 10 || true
    fi

    MIRROR_BASE=""
    REL_MM="$(cut -d. -f1,2 /etc/alpine-release 2>/dev/null || true)"
    BRANCH="latest-stable"
    if [ -n "$REL_MM" ]; then
        BRANCH="v$REL_MM"
    fi

    NET_TRY=0
    while [ "$NET_TRY" -lt 6 ]; do
        if wget -T 10 -qO /dev/null "https://dl-cdn.alpinelinux.org/alpine/$BRANCH/main/aarch64/APKINDEX.tar.gz" 2>/dev/null; then
            MIRROR_BASE="https://dl-cdn.alpinelinux.org/alpine/$BRANCH"
            break
        elif wget -T 10 -qO /dev/null "https://dl-cdn.alpinelinux.org/alpine/latest-stable/main/aarch64/APKINDEX.tar.gz" 2>/dev/null; then
            MIRROR_BASE="https://dl-cdn.alpinelinux.org/alpine/latest-stable"
            break
        elif wget -T 10 -qO /dev/null "http://dl-cdn.alpinelinux.org/alpine/latest-stable/main/aarch64/APKINDEX.tar.gz" 2>/dev/null; then
            MIRROR_BASE="http://dl-cdn.alpinelinux.org/alpine/latest-stable"
            break
        fi
        NET_TRY=$((NET_TRY + 1))
        sleep 2
    done

    [ -n "$MIRROR_BASE" ] || fail_installer "Cannot reach dl-cdn.alpinelinux.org. Verify iPad internet connection."

    printf '%s\n' \
        "$MIRROR_BASE/main" \
        "$MIRROR_BASE/community" \
        > /etc/apk/repositories
    run_logged apk update || fail_installer "apk update failed while refreshing Alpine repositories."

    emit_progress 25 "Partitioning NVMe disk (UEFI GPT) & installing Alpine base system..."

    export USE_EFI=1
    export ERASE_DISKS=/dev/nvme0n1
    export KERNELOPTS="console=tty0 console=ttyAMA0"
    run_logged setup-disk -m sys -s 0 -k virt -q /dev/nvme0n1 || fail_installer "setup-disk failed installing Alpine UEFI onto /dev/nvme0n1."

    mdev -s 2>/dev/null || true
    ROOT_PART=""
    EFI_PART=""
    for P in /dev/nvme0n1p*; do
        [ -b "$P" ] || continue
        INFO="$(blkid "$P" 2>/dev/null || true)"
        case "$INFO" in
            *'TYPE="ext4"'*) ROOT_PART="$P" ;;
            *'TYPE="vfat"'*) EFI_PART="$P" ;;
        esac
    done
    [ -b "$ROOT_PART" ] || fail_installer "Could not locate installed ext4 root partition on /dev/nvme0n1."

    emit_progress 40 "Mounting NVMe target & preparing chroot desktop installation..."

    mkdir -p /mnt/target
    mount "$ROOT_PART" /mnt/target || fail_installer "Failed mounting $ROOT_PART."
    mkdir -p /mnt/target/boot/efi /mnt/target/dev /mnt/target/dev/pts /mnt/target/proc /mnt/target/sys /mnt/target/etc/apk
    if [ -b "$EFI_PART" ]; then
        mount "$EFI_PART" /mnt/target/boot/efi || fail_installer "Failed mounting EFI partition $EFI_PART."
    fi

    rm -f /mnt/target/etc/local.d/10-winpad-desktop.start
    cp -f /etc/resolv.conf /mnt/target/etc/resolv.conf 2>/dev/null || true
    cp -f /etc/apk/repositories /mnt/target/etc/apk/repositories

    mkdir -p /mnt/target/etc/network
    printf '%s\n' \
        'auto lo' \
        'iface lo inet loopback' \
        '' \
        'auto eth0' \
        'iface eth0 inet dhcp' \
        > /mnt/target/etc/network/interfaces

    mount -o bind /dev /mnt/target/dev
    mount -o bind /dev/pts /mnt/target/dev/pts 2>/dev/null || true
    mount -o bind /proc /mnt/target/proc
    mount -o bind /sys /mnt/target/sys

    emit_progress 50 "Installing Xorg, XFCE4 desktop, LightDM, SPICE tools & Firefox (this takes 1-3 min)..."

    chroot /mnt/target /bin/sh -c '
        set -e
        apk update
        apk add --no-cache \
            eudev udev-init-scripts udev-init-scripts-openrc \
            xorg-server xf86-input-libinput xf86-video-fbdev mesa-dri-gallium \
            dbus dbus-openrc dbus-x11 \
            elogind elogind-openrc polkit-elogind polkit-openrc gvfs \
            xfce4 xfce4-terminal thunar mousepad \
            lightdm lightdm-openrc lightdm-gtk-greeter \
            font-dejavu adwaita-xfce-icon-theme \
            spice-vdagent spice-vdagent-openrc \
            firefox doas bash curl nano htop util-linux \
            zram-init zram-init-openrc
    ' >> "$LOG_FILE" 2>&1 || fail_installer "Desktop package installation failed inside chroot."

    emit_progress 82 "Configuring X11 display, SPICE integration, auto-login user & services..."

    mkdir -p /mnt/target/etc/X11/xorg.conf.d /mnt/target/etc/doas.d /mnt/target/etc/lightdm/lightdm.conf.d

    printf '%s\n' \
        'virtio_gpu' \
        'virtio_pci' \
        'virtio_input' \
        'virtio_console' \
        'uinput' \
        'evdev' \
        'usbhid' \
        'hid_generic' \
        > /mnt/target/etc/modules

    printf '%s\n' \
        'Section "ServerFlags"' \
        '    Option "BlankTime" "0"' \
        '    Option "StandbyTime" "0"' \
        '    Option "SuspendTime" "0"' \
        '    Option "OffTime" "0"' \
        'EndSection' \
        '' \
        'Section "OutputClass"' \
        '    Identifier "WinPadVirtioGPU"' \
        '    MatchDriver "virtio_gpu"' \
        '    Driver "modesetting"' \
        '    Option "AccelMethod" "none"' \
        'EndSection' \
        > /mnt/target/etc/X11/xorg.conf.d/20-winpad-display.conf

    printf '%s\n' 'permit nopass :wheel' > /mnt/target/etc/doas.d/20-wheel.conf

    SESSION_NAME="xfce"
    if [ -f /mnt/target/usr/share/xsessions/xfce.desktop ]; then
        SESSION_NAME="xfce"
    else
        FIRST_XSESSION="$(ls /mnt/target/usr/share/xsessions/*.desktop 2>/dev/null | head -n 1 || true)"
        if [ -n "$FIRST_XSESSION" ]; then
            SESSION_NAME="$(basename "$FIRST_XSESSION" .desktop)"
        fi
    fi

    printf '%s\n' \
        '[Seat:*]' \
        'greeter-session=lightdm-gtk-greeter' \
        "user-session=$SESSION_NAME" \
        'autologin-user=alpine' \
        'autologin-user-timeout=0' \
        > /mnt/target/etc/lightdm/lightdm.conf.d/50-winpad-autologin.conf

    if [ -f /mnt/target/etc/mkinitfs/mkinitfs.conf ]; then
        sed -i 's/^features="\(.*\)"/features="\1 nvme virtio"/' /mnt/target/etc/mkinitfs/mkinitfs.conf 2>/dev/null || true
    fi
    if [ -f /mnt/target/etc/default/grub ]; then
        sed -i 's/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT=1/' /mnt/target/etc/default/grub 2>/dev/null || true
    fi

    chroot /mnt/target /bin/sh -c '
        set -e

        rc-update del mdev sysinit 2>/dev/null || true
        rc-update del hwdrivers sysinit 2>/dev/null || true
        for svc in udev udev-trigger udev-settle; do
            [ -x "/etc/init.d/$svc" ] && rc-update add "$svc" sysinit || true
        done
        [ -x /etc/init.d/udev-postmount ] && rc-update add udev-postmount default || true

        [ -x /etc/init.d/networking ] && rc-update add networking boot || true
        for svc in dbus elogind polkit spice-vdagentd lightdm zram-init; do
            [ -x "/etc/init.d/$svc" ] && rc-update add "$svc" default || true
        done

        dbus-uuidgen --ensure 2>/dev/null || true

        if ! id alpine >/dev/null 2>&1; then
            adduser -D -g "WinPad Desktop User" -s /bin/sh alpine
        fi
        echo "alpine:alpine" | chpasswd
        echo "root:alpine" | chpasswd
        for grp in wheel audio video input netdev; do
            addgroup alpine "$grp" 2>/dev/null || true
        done

        apk add --no-cache pulseaudio pavucontrol 2>/dev/null || true

        KVER="$(ls /lib/modules 2>/dev/null | head -n 1 || true)"
        if [ -n "$KVER" ]; then
            mkinitfs "$KVER" 2>/dev/null || true
        else
            mkinitfs 2>/dev/null || true
        fi
        grub-mkconfig -o /boot/grub/grub.cfg 2>/dev/null || true
    ' >> "$LOG_FILE" 2>&1 || fail_installer "System configuration failed inside chroot."

    mkdir -p /mnt/target/home/alpine/.config/xfce4/xfconf/xfce-perchannel-xml /mnt/target/home/alpine/Desktop
    printf '%s\n' '[Desktop]' "Session=$SESSION_NAME" > /mnt/target/home/alpine/.dmrc
    printf '%s\n' \
        '<?xml version="1.0" encoding="UTF-8"?>' \
        '<channel name="xfce4-power-manager" version="1.0">' \
        '  <property name="xfce4-power-manager" type="empty">' \
        '    <property name="dpms-enabled" type="bool" value="false"/>' \
        '    <property name="blank-on-ac" type="int" value="0"/>' \
        '    <property name="inactivity-on-ac" type="int" value="0"/>' \
        '  </property>' \
        '</channel>' \
        > /mnt/target/home/alpine/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-power-manager.xml

    printf '%s\n' \
        'Welcome to Alpine Linux Desktop on WinPad!' \
        '' \
        'User: alpine (Auto-Login enabled)' \
        'Password / root: alpine' \
        'Admin command: doas apk add <package>' \
        > /mnt/target/home/alpine/Desktop/WinPad-Welcome.txt

    chroot /mnt/target chown -R alpine:alpine /home/alpine >> "$LOG_FILE" 2>&1 || true

    touch "$MARKER_FILE"

    emit_progress 96 "Finalizing disk writes & unmounting partitions..."
    sync
    umount /mnt/target/sys 2>/dev/null || true
    umount /mnt/target/proc 2>/dev/null || true
    umount /mnt/target/dev/pts 2>/dev/null || true
    umount /mnt/target/dev 2>/dev/null || true
    umount /mnt/target/boot/efi 2>/dev/null || true
    umount /mnt/target 2>/dev/null || true
    sync

    emit_progress 100 "Installation complete! Launching Alpine XFCE Desktop..."
    emit_serial "[WINPAD_ALPINE] READY_FOR_DESKTOP"

    sleep 2
    reboot -f || /sbin/reboot
    """#

    // MARK: - POSIX USTAR Tar Builder

    private enum TarEntry {
        case directory(String, mode: Int)
        case file(String, data: Data, mode: Int)
        case symlink(String, target: String)
    }

    private static func buildUSTARTar(entries: [TarEntry]) -> Data {
        var out = Data()
        let mtime = Int(Date().timeIntervalSince1970)
        for entry in entries {
            var header = Data(repeating: 0, count: 512)
            let name: String
            let mode: Int
            let size: Int
            let typeFlag: UInt8
            let linkName: String
            let payload: Data

            switch entry {
            case .directory(let n, let m):
                name = n
                mode = m
                size = 0
                typeFlag = UInt8(ascii: "5")
                linkName = ""
                payload = Data()
            case .file(let n, let d, let m):
                name = n
                mode = m
                size = d.count
                typeFlag = UInt8(ascii: "0")
                linkName = ""
                payload = d
            case .symlink(let n, let t):
                name = n
                mode = 0o777
                size = 0
                typeFlag = UInt8(ascii: "2")
                linkName = t
                payload = Data()
            }

            writeASCII(name, into: &header, at: 0, maxLen: 100)
            writeOctal(mode, width: 8, into: &header, at: 100)
            writeOctal(0, width: 8, into: &header, at: 108)
            writeOctal(0, width: 8, into: &header, at: 116)
            writeOctal(size, width: 12, into: &header, at: 124)
            writeOctal(mtime, width: 12, into: &header, at: 136)
            for idx in 148..<156 { header[idx] = 0x20 }
            header[156] = typeFlag
            writeASCII(linkName, into: &header, at: 157, maxLen: 100)
            writeASCII("ustar", into: &header, at: 257, maxLen: 6)
            header[263] = UInt8(ascii: "0")
            header[264] = UInt8(ascii: "0")
            writeASCII("root", into: &header, at: 265, maxLen: 32)
            writeASCII("root", into: &header, at: 297, maxLen: 32)
            writeOctal(0, width: 8, into: &header, at: 329)
            writeOctal(0, width: 8, into: &header, at: 337)

            let checksum = header.reduce(0) { $0 + Int($1) }
            let sumStr = String(format: "%06o", checksum)
            writeASCII(sumStr, into: &header, at: 148, maxLen: 7)
            header[155] = 0x20

            out.append(header)
            if !payload.isEmpty {
                out.append(payload)
                let rem = payload.count % 512
                if rem != 0 {
                    out.append(Data(repeating: 0, count: 512 - rem))
                }
            }
        }
        out.append(Data(repeating: 0, count: 1024))
        return out
    }

    private static func writeASCII(_ str: String, into data: inout Data, at offset: Int, maxLen: Int) {
        let bytes = Array(str.utf8.prefix(maxLen))
        for (i, b) in bytes.enumerated() {
            data[offset + i] = b
        }
    }

    private static func writeOctal(_ value: Int, width: Int, into data: inout Data, at offset: Int) {
        let digits = width - 1
        let formatted = String(value, radix: 8)
        let padded = String(repeating: "0", count: max(0, digits - formatted.count)) + formatted
        let trimmed = String(padded.suffix(digits))
        writeASCII(trimmed, into: &data, at: offset, maxLen: digits)
        data[offset + digits] = 0
    }

    // MARK: - Minimal ISO-9660 + Rock Ridge Builder

    private static func buildISO9660WithRockRidge(fileName: String, fileData: Data) -> Data {
        let sectorSize = 2048
        let fileSectors = max(1, (fileData.count + sectorSize - 1) / sectorSize)
        let totalSectors = max(64, 21 + fileSectors)

        var image = Data(repeating: 0, count: totalSectors * sectorSize)

        let rootRecord = makeISODirectoryRecord(
            extentLBA: 20,
            dataLength: UInt32(sectorSize),
            flags: 0x02,
            identifier: [0x00],
            systemUse: makeRootDotSystemUse()
        )

        // Sector 16: Primary Volume Descriptor
        var pvd = Data(repeating: 0, count: sectorSize)
        pvd[0] = 0x01
        writeASCII("CD001", into: &pvd, at: 1, maxLen: 5)
        pvd[6] = 0x01
        fillSpacePaddedASCII("LINUX", into: &pvd, at: 8, length: 32)
        fillSpacePaddedASCII("WINPAD_SEED", into: &pvd, at: 40, length: 32)
        writeBoth32(UInt32(totalSectors), into: &pvd, at: 80)
        writeBoth16(1, into: &pvd, at: 120)
        writeBoth16(1, into: &pvd, at: 124)
        writeBoth16(UInt16(sectorSize), into: &pvd, at: 128)
        writeBoth32(10, into: &pvd, at: 132)
        writeLE32(18, into: &pvd, at: 140)
        writeBE32(19, into: &pvd, at: 148)
        // PVD root directory record is always 34 bytes (fixed base without SU).
        let pvdRoot = makeISODirectoryRecord(extentLBA: 20, dataLength: UInt32(sectorSize), flags: 0x02, identifier: [0x00], systemUse: [])
        pvd.replaceSubrange(156..<190, with: pvdRoot)
        pvd[881] = 0x01
        image.replaceSubrange((16 * sectorSize)..<(17 * sectorSize), with: pvd)

        // Sector 17: Volume Descriptor Set Terminator
        var term = Data(repeating: 0, count: sectorSize)
        term[0] = 0xFF
        writeASCII("CD001", into: &term, at: 1, maxLen: 5)
        term[6] = 0x01
        image.replaceSubrange((17 * sectorSize)..<(18 * sectorSize), with: term)

        // Sector 18: L-Path Table
        var lpt = Data(repeating: 0, count: sectorSize)
        lpt[0] = 1
        lpt[1] = 0
        writeLE32(20, into: &lpt, at: 2)
        lpt[6] = 1
        lpt[7] = 0
        image.replaceSubrange((18 * sectorSize)..<(19 * sectorSize), with: lpt)

        // Sector 19: M-Path Table
        var mpt = Data(repeating: 0, count: sectorSize)
        mpt[0] = 1
        mpt[1] = 0
        writeBE32(20, into: &mpt, at: 2)
        mpt[6] = 0
        mpt[7] = 1
        image.replaceSubrange((19 * sectorSize)..<(20 * sectorSize), with: mpt)

        // Sector 20: Root Directory Extent
        var rootSector = Data()
        rootSector.append(contentsOf: rootRecord)
        let dotDotRecord = makeISODirectoryRecord(
            extentLBA: 20,
            dataLength: UInt32(sectorSize),
            flags: 0x02,
            identifier: [0x01],
            systemUse: makePXEntry(mode: 0o040755, links: 2)
        )
        rootSector.append(contentsOf: dotDotRecord)

        let fileSU = makePXEntry(mode: 0o100644, links: 1)
            + makeNMEntry(name: fileName)
            + [UInt8(ascii: "R"), UInt8(ascii: "R"), 5, 1, 0x09]
        let fileRecord = makeISODirectoryRecord(
            extentLBA: 21,
            dataLength: UInt32(fileData.count),
            flags: 0x00,
            identifier: Array("WINPAD01.GZ;1".utf8),
            systemUse: fileSU
        )
        rootSector.append(contentsOf: fileRecord)
        image.replaceSubrange((20 * sectorSize)..<(20 * sectorSize + rootSector.count), with: rootSector)

        // Sector 21+: File Extent
        let fileOffset = 21 * sectorSize
        image.replaceSubrange(fileOffset..<(fileOffset + fileData.count), with: fileData)
        return image
    }

    private static func makeRootDotSystemUse() -> [UInt8] {
        // SUSP SP indicator (magic BE EF, skip 0) + RRIP ER ("RRIP_1991A") + PX(dir) + RR(PX). Total = 7+18+36+5 = 66 (even).
        var su: [UInt8] = [
            UInt8(ascii: "S"), UInt8(ascii: "P"), 7, 1, 0xBE, 0xEF, 0x00,
            UInt8(ascii: "E"), UInt8(ascii: "R"), 18, 1, 10, 0, 0, 1
        ]
        su.append(contentsOf: "RRIP_1991A".utf8)
        su.append(contentsOf: makePXEntry(mode: 0o040755, links: 2))
        su.append(contentsOf: [UInt8(ascii: "R"), UInt8(ascii: "R"), 5, 1, 0x01])
        return su
    }

    private static func makePXEntry(mode: UInt32, links: UInt32) -> [UInt8] {
        // Matches Linux kernel `struct RR_PX_s`: header(4) + mode(8) + links(8) + uid(8) + gid(8) = 36 bytes.
        var px = Data(repeating: 0, count: 36)
        px[0] = UInt8(ascii: "P")
        px[1] = UInt8(ascii: "X")
        px[2] = 36
        px[3] = 1
        writeBoth32(mode, into: &px, at: 4)
        writeBoth32(links, into: &px, at: 12)
        writeBoth32(0, into: &px, at: 20)
        writeBoth32(0, into: &px, at: 28)
        return Array(px)
    }

    private static func makeNMEntry(name: String) -> [UInt8] {
        let nameBytes = Array(name.utf8)
        var nm: [UInt8] = [
            UInt8(ascii: "N"), UInt8(ascii: "M"), UInt8(5 + nameBytes.count), 1, 0x00
        ]
        nm.append(contentsOf: nameBytes)
        return nm
    }

    private static func makeISODirectoryRecord(
        extentLBA: UInt32,
        dataLength: UInt32,
        flags: UInt8,
        identifier: [UInt8],
        systemUse: [UInt8]
    ) -> [UInt8] {
        let baseLen = 33 + identifier.count
        let needsIdPad = (identifier.count % 2 == 0) ? 1 : 0
        let rawLen = baseLen + needsIdPad + systemUse.count
        let trailingPad = (rawLen % 2 != 0) ? 1 : 0
        let totalLen = rawLen + trailingPad

        var rec = Data(repeating: 0, count: totalLen)
        rec[0] = UInt8(totalLen)
        rec[1] = 0
        writeBoth32(extentLBA, into: &rec, at: 2)
        writeBoth32(dataLength, into: &rec, at: 10)
        // Recording date (years since 1900 = 127 -> 2027)
        rec[18] = 127
        rec[19] = 1
        rec[20] = 2
        rec[21] = 0
        rec[22] = 0
        rec[23] = 0
        rec[24] = 0
        rec[25] = flags
        rec[26] = 0
        rec[27] = 0
        writeBoth16(1, into: &rec, at: 28)
        rec[32] = UInt8(identifier.count)
        for (i, b) in identifier.enumerated() {
            rec[33 + i] = b
        }
        let suOffset = baseLen + needsIdPad
        for (i, b) in systemUse.enumerated() {
            rec[suOffset + i] = b
        }
        return Array(rec)
    }

    private static func fillSpacePaddedASCII(_ str: String, into data: inout Data, at offset: Int, length: Int) {
        let bytes = Array(str.utf8.prefix(length))
        for i in 0..<length {
            data[offset + i] = i < bytes.count ? bytes[i] : 0x20
        }
    }

    private static func writeLE32(_ value: UInt32, into data: inout Data, at offset: Int) {
        data[offset + 0] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
        data[offset + 2] = UInt8((value >> 16) & 0xFF)
        data[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    private static func writeBE32(_ value: UInt32, into data: inout Data, at offset: Int) {
        data[offset + 0] = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }

    private static func writeBoth32(_ value: UInt32, into data: inout Data, at offset: Int) {
        writeLE32(value, into: &data, at: offset)
        writeBE32(value, into: &data, at: offset + 4)
    }

    private static func writeBoth16(_ value: UInt16, into data: inout Data, at offset: Int) {
        data[offset + 0] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }
}
