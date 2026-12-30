# A distribution's boot media as a disk KubeVirt boots a machine from. The
# context holds disk.img, made by tools/node-disk.sh.
FROM scratch
COPY --chown=107:107 disk.img /disk/disk.img
