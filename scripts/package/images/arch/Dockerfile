# The build container of the Arch Linux packages of scripts/package/pacman: the Arch Linux base
# image, pinned by its digest, with the programs that scripts/package/build-tools.txt asks for in
# the pacman format. The packages come from the Arch Linux Archive snapshot of the day of the image
# (SNAPSHOT, YYYY/MM/DD, read from the image label by run-build.sh), as the epistle build does, so
# that the same image and the same snapshot give the same build.
#
# The clean stage is the proof image of pacman-test.sh: the same base and snapshot with only the
# programs of scripts/package/verify/test-tools.txt, and no container package, so that the proof
# installs the package as a user does. The build stage starts from it.

FROM docker.io/library/archlinux:base@sha256:ff915a70e9b20e35d4bd0b596df4d5955ad252c3df03b9fcc8f71890ea5ae334 AS clean

ARG SNAPSHOT
RUN test -n "${SNAPSHOT}" && echo "Server=https://archive.archlinux.org/repos/${SNAPSHOT}/\$repo/os/\$arch" > /etc/pacman.d/mirrorlist \
 && pacman -Syu --noconfirm --needed \
    util-linux shadow libcap curl grep sed gawk \
 && pacman -Scc --noconfirm \
 && rm -rf /var/lib/pacman/sync/* /var/cache/pacman/pkg/*

FROM clean

ARG SNAPSHOT
# btrfs-progs: the same storage drivers as the rpm build (the btrfs headers are present at build time).
RUN test -n "${SNAPSHOT}" && echo "Server=https://archive.archlinux.org/repos/${SNAPSHOT}/\$repo/os/\$arch" > /etc/pacman.d/mirrorlist \
 && pacman -Syu --noconfirm --needed \
    base-devel binutils btrfs-progs coreutils file findutils gawk git gettext gcc go grep gzip \
    libarchive libseccomp make man-db perl pkgconf protobuf python rust sed systemd tar zstd \
    containers-common libcap shadow util-linux \
 && pacman -Scc --noconfirm \
 && rm -rf /var/lib/pacman/sync/* /var/cache/pacman/pkg/*
