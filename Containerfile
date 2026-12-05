# syntax=docker/dockerfile:1
# Builds workerd-os in one self-contained StageX pipeline:
#   1. systemd-build / systemd-src : StageX musl systemd 261.2 (+networkd, +timesyncd, +tmpfiles, +seccomp, +openssl)
#   2. assemble / rootfs           : FROM scratch OS rootfs containing only systemd + workerd
#   3. pack / dist                 : deterministic hybrid BIOS + UEFI workerd-os.iso + SHA256SUMS

ARG SYSTEMD_VERSION=261.2
ARG SYSTEMD_SHA256=ed1059ff964f5df35b6056434cc17cc83f86dc913f10489948a0b19b6081c5ec
ARG WORKERD_IMAGE=docker.io/cloudflare/workerd@sha256:aba76a99291f2f3630473c42b5ca3afbe668ee54a7fbeb7882136e6e717f41be

# Stage 1: Build StageX musl systemd 261.2 (cached by BuildKit unless version/flags change)
FROM stagex/pallet-clang-meson-busybox@sha256:75342651e717ef54f7d0e9ccc8fccdc0f9f1d0f74f55fc83e000033e62c98ca2 AS systemd-build
COPY --from=stagex/core-coreutils@sha256:4941d68c446516fbe639dc711d6aad2c662f3899abf56aa5a936764f79da4d1f . /
COPY --from=stagex/core-libucontext@sha256:8664c449ebb7709a6c61725059a5391a577676342f23c963de7d23af6e4b5117 . /
COPY --from=stagex/user-gperf@sha256:92c811da4ecc99831d203d8d08d66f3eb8e314e28d6743864b3cc9367710143a . /
COPY --from=stagex/core-util-linux@sha256:3fb52dc65ef1c441de100512bc980bdcb5127cbd3f41e37dbff39d5743d9ab65 . /
COPY --from=stagex/user-kmod@sha256:d5d1895e1e6958b02cf4415eea6a40b907824b314d1801041321febf4755e293 . /
COPY --from=stagex/user-py-jinja2@sha256:495299afe30ea0faa64b9208423785ae1a92213ea44317ff21a79ec784119e51 . /
COPY --from=stagex/user-py-markupsafe@sha256:b9d1d95402fcb901a2c1c126c27b533c952b3ca2abfd2e9de81cdca488fce023 . /
COPY --from=stagex/user-py-elftools@sha256:52b0327a6482cd36bf0652874422803abb428668c165e79c4d3a1286b182d2bd . /
COPY --from=stagex/core-bash@sha256:f1e9107e8b2ce20c33dc47bf335d345bd337c51298efc7ca0e7805c3b8845bab . /
COPY --from=stagex/core-openssl@sha256:ef5159f30dd8c7c69fea779e609a50b0b0f3b47021c05595ae8f5467d41bf1d2 . /
COPY --from=stagex/user-libseccomp@sha256:9982f7c17f9e2fc2ce8730428d5dad091efcffcfaeaecaeec406df68a7d8b881 . /

ARG SYSTEMD_VERSION
ARG SYSTEMD_SHA256
ADD --checksum=sha256:${SYSTEMD_SHA256} \
    https://github.com/systemd/systemd/archive/refs/tags/v${SYSTEMD_VERSION}.tar.gz \
    /src/systemd-${SYSTEMD_VERSION}.tar.gz

ENV SOURCE_DATE_EPOCH=1
WORKDIR /src
RUN --network=none <<-EOF
	set -eu
	tar -xzf systemd-${SYSTEMD_VERSION}.tar.gz
	cd systemd-${SYSTEMD_VERSION}
	meson setup \
		--buildtype=release \
		-Dmode=release \
		-Dlibdir=/usr/lib \
		-Dversion-tag="${SYSTEMD_VERSION}-workerd-os" \
		-Dlibc=musl \
		-Dselinux=disabled \
		-Dblkid=enabled \
		-Dkmod=enabled \
		-Dopenssl=enabled \
		-Dseccomp=enabled \
		-Dgshadow=false \
		-Dutmp=false \
		-Duserdb=false \
		-Ddbus=disabled \
		-Dglib=disabled \
		-Dnss-mymachines=disabled \
		-Dnss-myhostname=false \
		-Dnss-resolve=disabled \
		-Dnss-systemd=false \
		-Dbacklight=false \
		-Dbinfmt=false \
		-Dbpf-framework=disabled \
		-Dcoredump=false \
		-Denvironment-d=false \
		-Dfirstboot=false \
		-Dhibernate=false \
		-Dhostnamed=false \
		-Dlink-udev-shared=false \
		-Dlogind=false \
		-Dmachined=false \
		-Dnetworkd=true \
		-Doomd=false \
		-Dportabled=false \
		-Dsysext=false \
		-Danalyze=false \
		-Dtimedated=false \
		-Dtimesyncd=true \
		-Dtmpfiles=true \
		-Dpolkit=disabled \
		-Dstatic-libudev=true \
		-Dman=disabled \
		-Dtests=false \
		-Dwerror=false \
		-Dsplit-bin=false \
		-Dtranslations=false \
		-Dxdg-autostart=false \
		-Daudit=disabled \
		-Dukify=disabled \
		-Dkernel-install=false \
		-Drfkill=false \
		-Dvmspawn=disabled \
		-Dhomed=disabled \
		-Dremote=disabled \
		-Dmountfsd=false \
		-Dsysupdate=disabled \
		-Dsysupdated=disabled \
		-Dbootloader=disabled \
		-Defi=true \
		. output
	meson compile -C output
	DESTDIR=/rootfs meson install --no-rebuild -C output
EOF

FROM stagex/core-filesystem@sha256:da28831927652291b0fa573092fd41c8c96ca181ea224df7bff40e1833c3db13 AS systemd-src
COPY --from=systemd-build /rootfs /
COPY --from=stagex/core-libucontext@sha256:8664c449ebb7709a6c61725059a5391a577676342f23c963de7d23af6e4b5117 /usr/lib/libucontext.so /usr/lib/libucontext.so.1 /usr/lib/
COPY --from=stagex/core-util-linux@sha256:3fb52dc65ef1c441de100512bc980bdcb5127cbd3f41e37dbff39d5743d9ab65 /usr/lib/libmount.so* /usr/lib/libblkid.so* /usr/lib/libuuid.so* /usr/lib/
COPY --from=stagex/user-kmod@sha256:d5d1895e1e6958b02cf4415eea6a40b907824b314d1801041321febf4755e293 /usr/lib/libkmod.so* /usr/lib/
COPY --from=stagex/core-libzstd@sha256:84c78c0000a4134df8a45661ab7e8ecb91dead720ff6b46c315380fb33cd0607 /usr/lib/libzstd.so* /usr/lib/
COPY --from=stagex/core-openssl@sha256:ef5159f30dd8c7c69fea779e609a50b0b0f3b47021c05595ae8f5467d41bf1d2 /usr/lib/libcrypto.so* /usr/lib/libssl.so* /usr/lib/
COPY --from=stagex/user-libseccomp@sha256:9982f7c17f9e2fc2ce8730428d5dad091efcffcfaeaecaeec406df68a7d8b881 /usr/lib/libseccomp.so* /usr/lib/

FROM ${WORKERD_IMAGE} AS workerd-src
FROM stagex/user-linux-server@sha256:9815db95f2001f942e4ccd66fd76b7cfd7338351746eb7e8b86803c694c9a2e7 AS kernel-src

# Static workerd-wrapped: resolves workerd's config (credential or S3 bucket), then execs workerd
FROM stagex/core-busybox@sha256:a094d1b5ad06943713e75849248d7f89546d15a3e74f42ec5b8f02375fd3706d AS wrapper-build
USER root
COPY --from=stagex/core-go@sha256:36f183111a10a1c392572c2a2e8305e96b8327fd6bfa554386701a09399484ac . /
COPY --from=stagex/core-musl@sha256:94f77e4b1841987a42efce52aac54dbf230c152cb55c62da1967189a2705df89 . /
COPY workerd-wrapped/ /src/
WORKDIR /src
ENV CGO_ENABLED=0 GOOS=linux GOARCH=amd64 GOTOOLCHAIN=local GOFLAGS=-trimpath GOCACHE=/tmp/gocache GOPATH=/tmp/gopath
RUN --network=none go vet ./... && go test ./... && go build -ldflags='-s -w -buildid=' -o /out/workerd-wrapped .

# Stage 2: Assemble the minimal FROM scratch rootfs (systemd + workerd only)
FROM stagex/core-filesystem@sha256:da28831927652291b0fa573092fd41c8c96ca181ea224df7bff40e1833c3db13 AS assemble
USER root
COPY --from=stagex/core-busybox@sha256:a094d1b5ad06943713e75849248d7f89546d15a3e74f42ec5b8f02375fd3706d . /
COPY --from=stagex/core-musl@sha256:94f77e4b1841987a42efce52aac54dbf230c152cb55c62da1967189a2705df89 . /
COPY --from=stagex/core-libzstd@sha256:84c78c0000a4134df8a45661ab7e8ecb91dead720ff6b46c315380fb33cd0607 . /

COPY --from=stagex/core-filesystem@sha256:da28831927652291b0fa573092fd41c8c96ca181ea224df7bff40e1833c3db13 . /sysroot/
COPY --from=stagex/core-musl@sha256:94f77e4b1841987a42efce52aac54dbf230c152cb55c62da1967189a2705df89 \
    /usr/lib/ld-musl-x86_64.so.1 \
    /usr/lib/libc.musl-x86_64.so.1 \
    /usr/lib/libc.so \
    /sysroot/usr/lib/

COPY --from=systemd-src . /sysroot/
COPY --from=stagex/core-util-linux@sha256:3fb52dc65ef1c441de100512bc980bdcb5127cbd3f41e37dbff39d5743d9ab65 \
    /usr/bin/mount \
    /usr/bin/umount \
    /sysroot/usr/bin/
COPY --from=stagex/core-util-linux@sha256:3fb52dc65ef1c441de100512bc980bdcb5127cbd3f41e37dbff39d5743d9ab65 \
    /usr/lib/libsmartcols.so* \
    /sysroot/usr/lib/

# StageX user-glibc runtime-only libraries (zero collisions with core-musl)
COPY --from=stagex/user-glibc@sha256:b90802ed5cfd2e7cc02ee37b9c19f29b163bd8b6ffaf6e8b80a752615e2f1496 \
    /usr/lib/ld-linux-x86-64.so.2 \
    /usr/lib/libc.so.6 \
    /usr/lib/libm.so.6 \
    /usr/lib/libdl.so.2 \
    /usr/lib/libpthread.so.0 \
    /usr/lib/librt.so.1 \
    /usr/lib/libresolv.so.2 \
    /usr/lib/libnss_dns.so.2 \
    /usr/lib/libnss_files.so.2 \
    /sysroot/usr/lib/

# workerd + its matching glibc libgcc_s.so.1 (with _dl_find_object@GLIBC_2.35)
COPY --from=workerd-src /usr/local/bin/workerd /sysroot/usr/local/bin/workerd
COPY --from=workerd-src /lib/x86_64-linux-gnu/libgcc_s.so.1 /sysroot/usr/lib/libgcc_s.so.1
COPY --from=wrapper-build /out/workerd-wrapped /sysroot/usr/local/bin/workerd-wrapped

# StageX CA root certificates bundle
COPY --from=stagex/core-ca-certificates@sha256:2e5d0da04413dfbc739f3009fe6616e90e733c463f8495ce6997b02c0832735c /etc/ssl/certs/ca-certificates.crt /sysroot/etc/ssl/certs/ca-certificates.crt

# workerd-os configuration and systemd units
COPY rootfs/ /sysroot/

RUN <<-SH
	set -eu

	# Trim non-runtime files and unused systemd tools
	rm -rf \
		/sysroot/usr/include \
		/sysroot/usr/share/man \
		/sysroot/usr/share/doc \
		/sysroot/usr/share/bash-completion \
		/sysroot/usr/share/zsh \
		/sysroot/usr/share/pkgconfig \
		/sysroot/usr/lib/pkgconfig \
		/sysroot/usr/lib/systemd/catalog \
		/sysroot/usr/lib/systemd/tests \
		/sysroot/usr/lib/systemd/user \
		/sysroot/usr/lib/systemd/user-generators \
		/sysroot/usr/lib/systemd/user-environment-generators \
		/sysroot/usr/lib/systemd/user-preset \
		/sysroot/usr/lib/systemd/repart \
		/sysroot/usr/lib/systemd/ssh_config.d \
		/sysroot/usr/lib/systemd/profile.d \
		/sysroot/usr/lib/systemd/systemd-nspawn \
		/sysroot/usr/lib/systemd/systemd-repart \
		/sysroot/usr/lib/systemd/systemd-dissect \
		/sysroot/usr/lib/systemd/systemd-sysinstall \
		/sysroot/usr/lib/systemd/systemd-localed \
		/sysroot/usr/lib/systemd/systemd-storagetm \
		/sysroot/usr/lib/systemd/systemd-storage-block \
		/sysroot/usr/lib/systemd/systemd-storage-fs \
		/sysroot/usr/lib/systemd/systemd-pstore \
		/sysroot/usr/lib/systemd/systemd-quotacheck \
		/sysroot/usr/lib/systemd/systemd-makefs \
		/sysroot/usr/lib/systemd/systemd-growfs \
		/sysroot/usr/lib/systemd/systemd-fsck \
		/sysroot/usr/lib/systemd/systemd-sleep \
		/sysroot/usr/lib/systemd/systemd-battery-check \
		/sysroot/usr/lib/systemd/systemd-vconsole-setup \
		/sysroot/usr/lib/systemd/systemd-bless-boot \
		/sysroot/usr/lib/systemd/systemd-boot-check-no-failures \
		/sysroot/usr/lib/systemd/systemd-ssh-issue \
		/sysroot/usr/lib/systemd/systemd-ssh-proxy \
		/sysroot/usr/lib/systemd/systemd-report* \
		/sysroot/usr/lib/systemd/systemd-factory-reset \
		/sysroot/usr/lib/systemd/systemd-nsresource* \
		/sysroot/usr/bin/systemd-nspawn \
		/sysroot/usr/bin/systemd-repart \
		/sysroot/usr/bin/systemd-dissect \
		/sysroot/usr/bin/systemd-sysinstall \
		/sysroot/usr/bin/systemd-mstack \
		/sysroot/usr/bin/systemd-analyze \
		/sysroot/usr/bin/storagectl \
		/sysroot/usr/bin/localectl \
		/sysroot/usr/bin/bootctl \
		/sysroot/usr/bin/busctl \
		/sysroot/usr/bin/run0 \
		/sysroot/usr/bin/mount.ddi \
		/sysroot/usr/bin/mount.mstack \
		/sysroot/usr/bin/mount.storage \
		/sysroot/usr/lib/systemd/system-generators/systemd-gpt-auto-generator \
		/sysroot/usr/lib/systemd/system-generators/systemd-ssh-generator \
		/sysroot/usr/lib/systemd/system-generators/systemd-bless-boot-generator \
		/sysroot/usr/lib/systemd/system-generators/systemd-factory-reset-generator \
		/sysroot/usr/lib/systemd/system-generators/systemd-getty-generator \
		/sysroot/usr/lib/systemd/system-generators/systemd-hibernate-resume-generator

	find /sysroot/usr/lib -name '*.a' -delete

	# Ensure /etc/initrd-release does NOT exist so systemd boots straight into normal mode
	rm -f /sysroot/etc/initrd-release /sysroot/usr/lib/initrd-release

	mkdir -p \
		/sysroot/proc \
		/sysroot/sys \
		/sysroot/dev \
		/sysroot/run \
		/sysroot/tmp \
		/sysroot/usr/sbin \
		/sysroot/var/lib/workerd \
		/sysroot/var/log \
		/sysroot/etc/credstore \
		/sysroot/etc/credstore.encrypted \
		/sysroot/etc/systemd/system/local-fs.target.wants \
		/sysroot/etc/systemd/system/sysinit.target.wants \
		/sysroot/etc/systemd/system/multi-user.target.wants \
		/sysroot/etc/systemd/system/network-online.target.wants \
		/sysroot/etc/systemd/system/sockets.target.wants

	chmod 1777 /sysroot/tmp
	chmod 0700 /sysroot/etc/credstore /sysroot/etc/credstore.encrypted /sysroot/var/lib/workerd
	chown 65532:65532 /sysroot/var/lib/workerd

	# PID 1 entrypoint (/init for initramfs, /usr/sbin/init for completeness)
	ln -snf /usr/lib/systemd/systemd /sysroot/init
	ln -snf /usr/lib/systemd/systemd /sysroot/usr/sbin/init

	# DNS resolution: point /etc/resolv.conf at systemd-resolved's stub resolver
	ln -snf /run/systemd/resolve/stub-resolv.conf /sysroot/etc/resolv.conf

	# Empty /etc/machine-id lets systemd initialize a transient machine ID in tmpfs
	: > /sysroot/etc/machine-id
	chmod 0444 /sysroot/etc/machine-id

	# Default target, graceful Ctrl+Alt+Del poweroff, & unit enablement
	ln -snf /usr/lib/systemd/system/multi-user.target /sysroot/etc/systemd/system/default.target
	ln -snf /usr/lib/systemd/system/poweroff.target /sysroot/etc/systemd/system/ctrl-alt-del.target
	ln -snf /etc/systemd/system/var-lib-workerd.mount /sysroot/etc/systemd/system/local-fs.target.wants/var-lib-workerd.mount
	ln -snf /usr/lib/systemd/system/systemd-timesyncd.service /sysroot/etc/systemd/system/sysinit.target.wants/systemd-timesyncd.service
	ln -snf /usr/lib/systemd/system/systemd-tmpfiles-setup.service /sysroot/etc/systemd/system/sysinit.target.wants/systemd-tmpfiles-setup.service
	ln -snf /usr/lib/systemd/system/systemd-network-generator.service /sysroot/etc/systemd/system/sysinit.target.wants/systemd-network-generator.service
	ln -snf /usr/lib/systemd/system/systemd-networkd.service /sysroot/etc/systemd/system/multi-user.target.wants/systemd-networkd.service
	ln -snf /usr/lib/systemd/system/systemd-resolved.service /sysroot/etc/systemd/system/multi-user.target.wants/systemd-resolved.service
	ln -snf /usr/lib/systemd/system/systemd-networkd-wait-online.service /sysroot/etc/systemd/system/network-online.target.wants/systemd-networkd-wait-online.service
	ln -snf /usr/lib/systemd/system/systemd-networkd.socket /sysroot/etc/systemd/system/sockets.target.wants/systemd-networkd.socket
	ln -snf /etc/systemd/system/workerd.service /sysroot/etc/systemd/system/multi-user.target.wants/workerd.service

	# Mask getty / shell / unused units (there is no shell, login, or kernel modules in workerd-os)
	for unit in \
		getty@.service \
		serial-getty@.service \
		console-getty.service \
		systemd-ask-password-console.path \
		systemd-ask-password-wall.path \
		systemd-remount-fs.service \
		systemd-random-seed.service \
		systemd-update-done.service \
		systemd-hwdb-update.service \
		systemd-vconsole-setup.service \
		systemd-journal-catalog-update.service \
		systemd-repart.service \
		systemd-repart.socket \
		systemd-storage-block.socket \
		systemd-storage-fs.socket \
		systemd-factory-reset.socket \
		systemd-factory-reset-request.service \
		systemd-modules-load.service \
		kmod-static-nodes.service \
		ldconfig.service; do
		ln -snf /dev/null "/sysroot/etc/systemd/system/${unit}"
	done

	find /sysroot -exec touch -h -d '@1' {} +
SH

# Pure FROM scratch OCI representation of the OS rootfs
FROM scratch AS rootfs
COPY --from=assemble /sysroot/ /

# Stage 3: Pack deterministic initramfs + kernel into a single hybrid BIOS + UEFI ISO
FROM assemble AS pack
COPY --from=stagex/core-xz@sha256:89e995d7fd91256fe9501e64ba4ae7cb43e44889b84c0ae2c6d2fde19b9997b5 . /
COPY --from=stagex/core-zlib@sha256:6b843e1875989a330d0b2051ddd1ab0178f01c9f476fb64727c8bd388eda9839 . /
COPY --from=stagex/user-syslinux@sha256:1fb64bb6416aa241ce7f489605c575e7288afcd79f8caffed8409ec66a11769f . /
COPY --from=stagex/user-grub@sha256:af916ae5d1fbdb631aa501acaf54133130575e4c923aa4e2a4286554c2b4371a . /
COPY --from=stagex/user-xorriso@sha256:a98e77907bbeaf7b53f831935a26062210ac752b4c55b3441dba2e2b00f72093 . /
COPY --from=stagex/user-dosfstools@sha256:e9aab909cb4fb6849968bb13dba7abca03a582b5b27a7e28748dd8d530f86a01 . /
COPY --from=stagex/user-mtools@sha256:c06ce125dd2140fc65d5417fcb193eb553199688c400b624711975a5852e76a2 . /
COPY --from=kernel-src /bzImage /iso/boot/vmlinuz

ENV TZ=UTC
ENV SOURCE_DATE_EPOCH=1

RUN <<-SH
	set -eu
	mkdir -p /iso/boot/isolinux /iso/boot/grub /out

	# 1. Deterministic zstd initramfs
	(cd /sysroot && find . | LC_ALL=C sort | cpio -o -H newc --quiet --ignore-devno --renumber-inodes | zstd -19 -T0 -o /iso/boot/initramfs.cpio.zst)

	# 2. BIOS bootloader: SYSLINUX isolinux (press Tab or type `workerd-os <args>` for one-off credentials)
	cp /usr/share/syslinux/isolinux.bin /usr/share/syslinux/ldlinux.c32 /iso/boot/isolinux/
	cat > /iso/boot/isolinux/isolinux.cfg <<-'CFG'
		SERIAL 0 115200
		DEFAULT workerd-os
		PROMPT 1
		TIMEOUT 20

		LABEL workerd-os
		    KERNEL /boot/vmlinuz
		    INITRD /boot/initramfs.cpio.zst
		    APPEND console=tty0 console=ttyS0,115200n8 rdinit=/init quiet systemd.show_status=auto
	CFG

	# 3. UEFI bootloader: minimal x86_64-efi GRUB reading the same /boot/{vmlinuz,initramfs.cpio.zst} (no duplication)
	cat > /iso/boot/grub/grub.cfg <<-'CFG'
		serial --unit=0 --speed=115200
		terminal_input console serial
		terminal_output console serial

		set timeout=2
		set default=0

		menuentry "workerd-os" {
		    linux /boot/vmlinuz console=tty0 console=ttyS0,115200n8 rdinit=/init quiet systemd.show_status=auto
		    initrd /boot/initramfs.cpio.zst
		}
	CFG

	cat > /tmp/early.cfg <<-'EARLY'
		search --no-floppy --label --set=root WORKERD_OS
		set prefix=($root)/boot/grub
		normal
	EARLY

	grub-mkimage \
		-O x86_64-efi \
		-d /usr/lib/grub/x86_64-efi \
		-p /boot/grub \
		-c /tmp/early.cfg \
		-o /tmp/BOOTX64.EFI \
		iso9660 fat part_gpt part_msdos search search_label normal configfile linux serial terminal efi_gop efi_uga all_video echo test reboot halt

	touch -d '@1' /tmp/BOOTX64.EFI
	dd if=/dev/zero of=/tmp/efiboot.img bs=1024 count=2880 status=none
	mkfs.fat -F 12 -i 574f524b -n WORKERD_EFI --invariant /tmp/efiboot.img >/dev/null
	mmd -i /tmp/efiboot.img ::/EFI ::/EFI/BOOT
	mcopy -m -i /tmp/efiboot.img /tmp/BOOTX64.EFI ::/EFI/BOOT/BOOTX64.EFI

	find /iso -exec touch -h -d '@1' {} +

	# 4. Deterministic hybrid BIOS + UEFI ISO (boots as CD-ROM, IPMI virtual media, or dd'd USB/SSD)
	xorriso -as mkisofs \
		-R -J \
		-V "WORKERD_OS" \
		--modification-date=1970010100000000 \
		-isohybrid-mbr /usr/share/syslinux/isohdpfx.bin \
		-partition_offset 16 \
		-appended_part_as_gpt \
		-iso_mbr_part_type a2a0d0ebe5b9334487c068b6b72699c7 \
		-c boot/isolinux/boot.cat \
		-b boot/isolinux/isolinux.bin \
		-no-emul-boot -boot-load-size 4 -boot-info-table \
		-eltorito-alt-boot \
		-e --interval:appended_partition_2:all:: \
		-no-emul-boot \
		-append_partition 2 0xef /tmp/efiboot.img \
		-o /out/workerd-os-x86_64.iso \
		/iso

	cd /out
	sha256sum workerd-os-x86_64.iso > SHA256SUMS
	ls -lh /out
SH

# Default export stage for `docker build --platform linux/amd64 --output dist .`
FROM scratch AS dist
COPY --from=pack /out/ /
