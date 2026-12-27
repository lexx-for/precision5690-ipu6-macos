#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""
cpd_dump.py - inspect an Intel IPU6/IPU6EP-MTL CPD firmware file
(e.g. ipu6epmtl_fw.bin) before/after porting ipu6-cpd.c to the kext.

Layout reference (Linux, GPL-2.0):
  drivers/media/pci/intel/ipu6/ipu6-cpd.h, ipu6-cpd.c

Usage:  python tools/cpd_dump.py path/to/ipu6epmtl_fw.bin
"""
import struct
import sys

CPD_HDR_MARK = 0x44504324          # "$CPD"
PKG_DIR_HDR_MARK = 0x5F4955504B44525F  # "_IUPKDR_"
MAX_COMPONENT_ID = 127

ENT_FMT = "<12sII4s"
ENT_SIZE = struct.calcsize(ENT_FMT)  # 24 bytes


def u32(buf, off):
    return struct.unpack_from("<I", buf, off)[0]


def u64(buf, off):
    return struct.unpack_from("<Q", buf, off)[0]


def cstr(b):
    return b.split(b"\0", 1)[0].decode("ascii", "replace")


def main(path):
    data = open(path, "rb").read()
    print(f"file      : {path}  ({len(data)} bytes, {len(data)/1048576:.2f} MiB)")
    if len(data) < 12:
        sys.exit("too small for a CPD header")

    hdr_mark, ent_cnt, hdr_ver, ent_ver, hdr_len = struct.unpack_from("<IIBBB", data, 0)
    print(f"hdr_mark  : 0x{hdr_mark:08x}  {'OK ($CPD)' if hdr_mark == CPD_HDR_MARK else 'BAD'}")
    print(f"ent_cnt   : {ent_cnt}")
    print(f"hdr_ver   : 0x{hdr_ver:02x}  ent_ver: 0x{ent_ver:02x}  hdr_len: 0x{hdr_len:02x}")

    entries = []
    for i in range(ent_cnt):
        off = hdr_len + i * ENT_SIZE
        if off + ENT_SIZE > len(data):
            print(f"  entry {i}: truncated")
            break
        name, offset, length, rsvd = struct.unpack_from(ENT_FMT, data, off)
        entries.append((cstr(name), offset, length))
        print(f"  entry[{i}] name={cstr(name):<12} offset=0x{offset:08x} len={length} (0x{length:x})")

    if not entries:
        return

    # ---- metadata (entry 1 in the classic IPU6 layout) ----
    if len(entries) > 1:
        _, moff, mlen = entries[1]
        meta = data[moff:moff + mlen]
        print(f"\nmetadata  : offset=0x{moff:x} len={mlen}")
        if len(meta) >= 24:
            extn_type, extn_len, img_type = struct.unpack_from("<III", meta, 0)
            print(f"  extn_type={extn_type} (0x10 = IUNIT)  len={extn_len}  img_type={img_type} (2 = MAIN_FW)")
            body = meta[28:]   # ipu6_cpd_metadata_extn = 3 * u32 + 16-byte rsvd
            # classic ipu6_cpd_metadata_cmpnt = 4+4+4 + 48-byte sha + 4 + 4 + 16 = 84 bytes
            if ent_ver == 0 or mlen > 0:
                for idx, cmpt in enumerate(range(0, len(body), 84), start=1):
                    chunk = body[cmpt:cmpt + 84]
                    if len(chunk) < 84:
                        break
                    cid, csize, cver = struct.unpack_from("<III", chunk, 0)
                    entry_point, icache = struct.unpack_from("<II", chunk, 60)
                    print(f"  cmpnt[{idx}]: id={cid:<3} size={csize:<8} ver=0x{cver:08x} "
                          f"entry=0x{entry_point:08x} icache_offs=0x{icache:08x}")

    # ---- module data (entry 2): inner CPD with the package directory ----
    if len(entries) > 2:
        _, doff, dlen = entries[2]
        mod = data[doff:doff + dlen]
        print(f"\nmoduledata: offset=0x{doff:x} len={dlen}")
        if len(mod) >= 32:
            mh = struct.unpack_from("<6I11s7s2s", mod, 0)
            sys_ver = mh[6].split(b"\0")[0].decode("ascii", "replace")
            fw_arch = mh[7].split(b"\0")[0].decode("ascii", "replace")
            print(f"  hdr_len={mh[0]} endian=0x{mh[1]:x} target_platform_type={mh[5]} "
                  f"sys_ver={sys_ver} fw_arch_ver={fw_arch}")
            inner = mod[mh[0]:]
            if len(inner) >= 12:
                ih_mark, ih_ent, ih_hv, ih_ev, ih_len = struct.unpack_from("<IIBBB", inner, 0)
                print(f"  inner dir: mark=0x{ih_mark:08x} ent_cnt={ih_ent} hdr_ver=0x{ih_hv:x} hdr_len=0x{ih_len:x}")
                for j in range(ih_ent):
                    off = ih_len + j * ENT_SIZE
                    if off + ENT_SIZE > len(inner):
                        break
                    nm, o, l, _ = struct.unpack_from(ENT_FMT, inner, off)
                    print(f"    dir[{j}] name={cstr(nm):<12} offset=0x{o:x} len={l}")
                    if l and o + l <= len(mod) + mh[0]:
                        blob = inner[o:o + 16]
                        print(f"           first bytes: {blob.hex(' ')}")

    print("\nPDK entry encoding (what the kext must build, ipu6_cpd_parse_module_data):")
    print("  qword0 = _IUPKDR_")
    print("  qword1 = ent_cnt + 1")
    print("  qwordN = (type << 48) | (version << 32) | size   (type = component id)")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
