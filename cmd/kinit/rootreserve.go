package main

import (
	"encoding/binary"
	"fmt"
	"hash/crc32"
	"os"
)

// ext4 superblock layout, from the kernel's struct ext4_super_block.
const (
	superblockOffset   = 1024
	superblockSize     = 1024
	sbRBlocksCountLo   = 0x08
	sbMagic            = 0x38
	sbFeatureIncompat  = 0x60
	sbFeatureROCompat  = 0x64
	sbRBlocksCountHi   = 0x154
	sbChecksumType     = 0x175
	sbChecksum         = 0x3fc
	incompat64Bit      = 0x80
	roCompatMetaCsum   = 0x400
	checksumTypeCRC32C = 1
)

var castagnoli = crc32.MakeTable(crc32.Castagnoli)

// clearRootReserve sets the blocks ext4 reserves for root on the state
// partition to zero. mkfs.ext4 reserves 5% by default, and the kubelet sees
// only what is available to everyone: on a nearly full partition it evicts
// pods while that 5% sits unused, because everything here runs as root
// anyway. The node keeps its own reserve for a full partition instead (see
// keepSpaceReserve). It runs before the partition is mounted, so the change
// also reaches nodes installed before the installer formatted with -m 0.
// It reports whether it changed the superblock.
func clearRootReserve(dev string) (bool, error) {
	f, err := os.OpenFile(dev, os.O_RDWR|os.O_SYNC, 0)
	if err != nil {
		return false, err
	}
	defer f.Close()
	sb := make([]byte, superblockSize)
	if _, err := f.ReadAt(sb, superblockOffset); err != nil {
		return false, err
	}
	changed, err := zeroRootReserve(sb)
	if err != nil || !changed {
		return false, err
	}
	if _, err := f.WriteAt(sb, superblockOffset); err != nil {
		return false, err
	}
	return true, nil
}

// zeroRootReserve edits a superblock in place: reserved blocks to zero and,
// with metadata checksums, a checksum that matches again.
func zeroRootReserve(sb []byte) (bool, error) {
	le := binary.LittleEndian
	if len(sb) != superblockSize || le.Uint16(sb[sbMagic:]) != 0xef53 {
		return false, fmt.Errorf("not an ext4 superblock")
	}
	is64 := le.Uint32(sb[sbFeatureIncompat:])&incompat64Bit != 0
	csum := le.Uint32(sb[sbFeatureROCompat:])&roCompatMetaCsum != 0
	if csum {
		if sb[sbChecksumType] != checksumTypeCRC32C {
			return false, fmt.Errorf("unknown superblock checksum type %d", sb[sbChecksumType])
		}
		if le.Uint32(sb[sbChecksum:]) != superblockChecksum(sb) {
			return false, fmt.Errorf("superblock checksum mismatch; leaving it to fsck")
		}
	}
	reserved := uint64(le.Uint32(sb[sbRBlocksCountLo:]))
	if is64 {
		reserved |= uint64(le.Uint32(sb[sbRBlocksCountHi:])) << 32
	}
	if reserved == 0 {
		return false, nil
	}
	le.PutUint32(sb[sbRBlocksCountLo:], 0)
	if is64 {
		le.PutUint32(sb[sbRBlocksCountHi:], 0)
	}
	if csum {
		le.PutUint32(sb[sbChecksum:], superblockChecksum(sb))
	}
	return true, nil
}

// superblockChecksum is the kernel's crc32c_le(~0, sb, offset of s_checksum),
// which has no final inversion; Go's Checksum has one.
func superblockChecksum(sb []byte) uint32 {
	return ^crc32.Checksum(sb[:sbChecksum], castagnoli)
}
