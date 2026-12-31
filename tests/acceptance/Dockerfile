# Image of the acceptance tests (run.sh). Real storage tools; strace only
# watches the arguments of the processes the installer starts.
FROM debian:trixie-slim
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      cryptsetup-bin lvm2 mdadm parted dosfstools e2fsprogs fdisk file hdparm \
      util-linux python3 kmod strace && \
    rm -rf /var/lib/apt/lists/*
