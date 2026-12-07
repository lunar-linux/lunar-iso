# Build host for lunar-iso: only the host tools the build needs. The tree
# itself is bind-mounted at runtime (mkfiles/docker.mk), so BUILD/, spool/
# and cache/ stay on the host's filesystem.
FROM debian:trixie-slim

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      bison build-essential bzip2 ca-certificates cpio file gawk git m4 \
      patch perl python3 rsync texinfo wget xz-utils \
      dosfstools e2fsprogs mtools squashfs-tools xorriso \
      fdisk qemu-utils util-linux && \
    rm -rf /var/lib/apt/lists/*

# The makefiles and the chroot steps expect /bin/sh to be bash, as on a
# Lunar host (brace expansion, for one); Debian's is dash
RUN ln -sf bash /bin/sh
