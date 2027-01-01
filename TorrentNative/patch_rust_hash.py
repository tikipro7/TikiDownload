"""Patch only the pinned libtorrent POSIX disk hashing seam, idempotently."""
from pathlib import Path
import sys
p=Path(sys.argv[1])/'src/posix_disk_io.cpp'
s=p.read_text()
mark='// TIKI_RUST_HASH_250'
if mark in s:
    sys.exit(0)
def replace(old,new):
    global s
    if s.count(old)!=1:
        raise SystemExit('Unexpected libtorrent source; refusing Rust patch: '+old[:80])
    s=s.replace(old,new,1)
replace('#include <vector>','#include <vector>\n#include "RustCore.h"\n'+mark)
replace('using aux::posix_storage;', '''using aux::posix_storage;
    struct tiki_hash_state {
        void* state = td_rust_hash_new(160);
        ~tiki_hash_state() { td_rust_hash_free(state); }
        void disable() { td_rust_hash_free(state); state=nullptr; }
    };
    sha256_hash tiki_hash256(span<char const> data) {
        sha256_hash result;
        if (td_rust_sha256(data.data(), static_cast<std::size_t>(data.size()),
                reinterpret_cast<unsigned char*>(result.data()))==0) return result;
        hasher256 original;
        if (!data.empty()) original.update(data);
        return original.final();
    }''')
replace('\t\t\thasher ph;','\t\t\ttiki_hash_state rust_piece;')
replace('''if (v1)
					ph.update(b.first(std::min(ret, len)));
				if (v2_block)
					block_hashes[i] = hasher256(b.first(std::min(ret, len2))).final();''','''if (v1 && rust_piece.state &&
                    td_rust_hash_update(rust_piece.state,b.data(),static_cast<std::size_t>(std::min(ret,len)))!=0)
                    rust_piece.disable();
                if (v2_block)
                    block_hashes[i] = tiki_hash256(b.first(std::min(ret,len2)));''')
replace('sha1_hash const hash = v1 ? ph.final() : sha1_hash();','''sha1_hash hash;
            if (v1 && (!rust_piece.state ||
                td_rust_hash_finish(rust_piece.state,reinterpret_cast<unsigned char*>(hash.data()))!=0)) {
                // Rust failed: re-read this same piece with the original streaming hasher.
                // Preserve storage error propagation; never accept unverified data.
                hasher ph;
                if (!error.ec) {
                    for (int pos=0; pos<piece_size; pos+=default_block_size) {
                        int const len=std::min(default_block_size,piece_size-pos);
                        span<char> const b={buffer.data(),len};
                        int const ret=st->read(m_settings,b,piece,pos,error);
                        if (ret<=0) break;
                        ph.update(b.first(std::min(ret,len)));
                    }
                }
                hash=ph.final();
            }''')
replace('''hasher256 ph;
			span<char> const b = {buffer.data(), len};
			int const ret = st->read(m_settings, b, piece, offset, error);
			if (ret > 0)
				ph.update(b.first(ret));

			sha256_hash const hash = ph.final();''','''span<char> const b = {buffer.data(), len};
            int const ret = st->read(m_settings, b, piece, offset, error);
            sha256_hash const hash = tiki_hash256(b.first(std::max(0,ret)));''')
p.write_text(s)
