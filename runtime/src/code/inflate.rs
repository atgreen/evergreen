// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Chipz whole-stream decoder, adapted from Evergreen c0926876 container.rs.
//! The caller owns the input until decoding and checksum checks finish.

use super::{ConsSpace, Execution};

pub(super) fn decode(exec: &mut Execution, heap: &mut ConsSpace, args: &[usize]) -> usize {
    let [source, format] = *args else {
        return exec.nil;
    };
    let format = match format {
        0 => Compression::Deflate,
        2 => Compression::Zlib,
        4 => Compression::Gzip,
        _ => return exec.nil,
    };
    let Some(input) = heap.objects.octet_slice(source) else {
        return exec.nil;
    };
    let Ok(bytes) = decompress(format, input) else {
        return exec.nil;
    };
    let Some(vector) = heap.octets(bytes.len(), 0) else {
        exec.pending = exec.storage_error;
        return 0;
    };
    heap.objects
        .octet_slice_mut(vector)
        .unwrap()
        .copy_from_slice(&bytes);
    super::allocation_result(exec, Some(vector), heap.objects.due())
}

fn u16_at(bytes: &[u8], at: usize) -> u16 {
    u16::from_le_bytes([bytes[at], bytes[at + 1]])
}

fn u32_at(bytes: &[u8], at: usize) -> u32 {
    u32::from_le_bytes(bytes[at..at + 4].try_into().unwrap())
}

const CRC_TABLE: [u32; 256] = {
    let mut table = [0u32; 256];
    let mut i = 0;
    while i < 256 {
        let mut c = i as u32;
        let mut k = 0;
        while k < 8 {
            c = if c & 1 != 0 {
                0xedb8_8320 ^ (c >> 1)
            } else {
                c >> 1
            };
            k += 1;
        }
        table[i] = c;
        i += 1;
    }
    table
};

fn crc32(bytes: &[u8]) -> u32 {
    !bytes.iter().fold(!0u32, |c, &b| {
        CRC_TABLE[((c ^ b as u32) & 0xff) as usize] ^ (c >> 8)
    })
}

// Decode canonical Huffman codes one bit at a time.

struct Bits<'a> {
    input: &'a [u8],
    pos: usize,
    buffer: u64,
    count: u32,
}

impl Bits<'_> {
    fn take(&mut self, need: u32) -> Result<u32, String> {
        while self.count < need {
            let byte = *self
                .input
                .get(self.pos)
                .ok_or("deflate stream ends early")?;
            self.pos += 1;
            self.buffer |= (byte as u64) << self.count;
            self.count += 8;
        }
        let value = (self.buffer & ((1u64 << need) - 1)) as u32;
        self.buffer >>= need;
        self.count -= need;
        Ok(value)
    }

    /// Load whole bytes until at least 57 bits are buffered or the input
    /// ends. The caller checks COUNT before consuming.
    #[inline]
    fn refill(&mut self) {
        while self.count <= 56 {
            let Some(&byte) = self.input.get(self.pos) else { break };
            self.pos += 1;
            self.buffer |= (byte as u64) << self.count;
            self.count += 8;
        }
    }
}

/// Codes up to this many bits decode with one table lookup.
const FAST_BITS: u32 = 10;

struct Huffman {
    /// Number of codes of each length 0..=15.
    count: [u16; 16],
    /// Symbols ordered by code.
    symbol: Vec<u16>,
    /// Indexed by the next FAST_BITS input bits: the symbol and, above
    /// bit 16, its code length, or 0 for a longer or invalid code.
    fast: Vec<u32>,
}

impl Huffman {
    fn new(lengths: &[u8]) -> Result<Huffman, String> {
        let mut count = [0u16; 16];
        for &len in lengths {
            count[len as usize] += 1;
        }
        let mut left = 1i32;
        for &codes in &count[1..] {
            left = (left << 1) - codes as i32;
            if left < 0 {
                return Err("over-subscribed Huffman code".into());
            }
        }
        let mut offsets = [0u16; 16];
        for len in 1..15 {
            offsets[len + 1] = offsets[len] + count[len];
        }
        let mut symbol = vec![0u16; lengths.len()];
        for (sym, &len) in lengths.iter().enumerate() {
            if len != 0 {
                symbol[offsets[len as usize] as usize] = sym as u16;
                offsets[len as usize] += 1;
            }
        }
        // Canonical codes, first code of each length (RFC 1951 3.2.2). The
        // stream sends a code's high bit first, so the table index, read
        // low bit first, holds it reversed.
        let mut next = [0u32; 16];
        let mut code = 0u32;
        for len in 1..16 {
            code = (code + if len > 1 { count[len - 1] as u32 } else { 0 }) << 1;
            next[len] = code;
        }
        let mut fast = vec![0u32; 1 << FAST_BITS];
        for (sym, &len) in lengths.iter().enumerate() {
            if len == 0 {
                continue;
            }
            let len = len as u32;
            let code = next[len as usize];
            next[len as usize] += 1;
            if len <= FAST_BITS {
                let reversed = code.reverse_bits() >> (32 - len);
                let entry = sym as u32 | len << 16;
                let mut i = reversed as usize;
                while i < fast.len() {
                    fast[i] = entry;
                    i += 1 << len;
                }
            }
        }
        Ok(Huffman { count, symbol, fast })
    }

    #[inline]
    fn decode(&self, bits: &mut Bits) -> Result<u16, String> {
        if bits.count < FAST_BITS {
            bits.refill();
        }
        let entry = self.fast[(bits.buffer & ((1 << FAST_BITS) - 1)) as usize];
        let len = entry >> 16;
        if len != 0 && len <= bits.count {
            bits.buffer >>= len;
            bits.count -= len;
            return Ok(entry as u16);
        }
        let (mut code, mut first, mut index) = (0i32, 0i32, 0i32);
        for len in 1..16 {
            code |= bits.take(1)? as i32;
            let count = self.count[len] as i32;
            if code - count < first {
                return Ok(self.symbol[(index + code - first) as usize]);
            }
            index += count;
            first = (first + count) << 1;
            code <<= 1;
        }
        Err("invalid Huffman code".into())
    }
}

const LENGTH_BASE: [u16; 29] = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131,
    163, 195, 227, 258,
];
const LENGTH_EXTRA: [u8; 29] = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
];
const DISTANCE_BASE: [u16; 30] = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537,
    2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
];
const DISTANCE_EXTRA: [u8; 30] = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13,
    13,
];

/// Decode the raw deflate stream at the start of `input`, producing at most
/// `limit` bytes. Returns the output and the number of input bytes the stream
/// occupied, so a caller can read a trailer that follows it.
/// A raw deflate stream of at most LIMIT bytes.
#[cfg(test)]
pub(super) fn inflate_raw(input: &[u8], limit: usize) -> Result<(Vec<u8>, usize), String> {
    inflate_prefix(input, limit)
}

/// Inflate the raw deflate stream at the start of INPUT into exactly OUT,
/// which it must fill. Returns the input bytes used.
pub(super) fn inflate_raw_into(input: &[u8], out: &mut [u8]) -> Result<usize, String> {
    let size = out.len();
    let mut sink = Fixed { buf: out, len: 0 };
    let used = inflate_stream(input, size, &mut sink)?;
    if sink.len != size {
        return Err("inflated output is short".into());
    }
    Ok(used)
}

/// Where inflated bytes go: a growing vector, or a slice of known size.
trait Sink {
    fn len(&self) -> usize;
    fn push(&mut self, byte: u8);
    fn extend_from_slice(&mut self, bytes: &[u8]);
    fn extend_from_within(&mut self, range: std::ops::Range<usize>);
}

impl Sink for Vec<u8> {
    fn len(&self) -> usize {
        Vec::len(self)
    }
    fn push(&mut self, byte: u8) {
        Vec::push(self, byte)
    }
    fn extend_from_slice(&mut self, bytes: &[u8]) {
        Vec::extend_from_slice(self, bytes)
    }
    fn extend_from_within(&mut self, range: std::ops::Range<usize>) {
        Vec::extend_from_within(self, range)
    }
}

/// The callers check every write against the slice's length first.
struct Fixed<'a> {
    buf: &'a mut [u8],
    len: usize,
}

impl Sink for Fixed<'_> {
    fn len(&self) -> usize {
        self.len
    }
    fn push(&mut self, byte: u8) {
        self.buf[self.len] = byte;
        self.len += 1;
    }
    fn extend_from_slice(&mut self, bytes: &[u8]) {
        self.buf[self.len..self.len + bytes.len()].copy_from_slice(bytes);
        self.len += bytes.len();
    }
    fn extend_from_within(&mut self, range: std::ops::Range<usize>) {
        let n = range.len();
        self.buf.copy_within(range, self.len);
        self.len += n;
    }
}

pub(super) fn inflate_prefix(input: &[u8], limit: usize) -> Result<(Vec<u8>, usize), String> {
    let mut out = Vec::with_capacity(limit.min(input.len().saturating_mul(4)));
    let used = inflate_stream(input, limit, &mut out)?;
    Ok((out, used))
}

fn inflate_stream<S: Sink>(input: &[u8], limit: usize, out: &mut S) -> Result<usize, String> {
    let size = limit;
    let mut bits = Bits {
        input,
        pos: 0,
        buffer: 0,
        count: 0,
    };
    loop {
        let last = bits.take(1)?;
        match bits.take(2)? {
            0 => {
                // Stored: realign to a byte, then LEN and its complement.
                bits.buffer = 0;
                bits.count = 0;
                let header = input
                    .get(bits.pos..bits.pos + 4)
                    .ok_or("deflate stream ends early")?;
                let len = u16_at(header, 0);
                if len != !u16_at(header, 2) {
                    return Err("stored block length check failed".into());
                }
                bits.pos += 4;
                let block = input
                    .get(bits.pos..bits.pos + len as usize)
                    .ok_or("deflate stream ends early")?;
                if out.len() + block.len() > size {
                    return Err("inflated output exceeds limit".into());
                }
                out.extend_from_slice(block);
                bits.pos += len as usize;
            }
            1 => {
                let mut lengths = [0u8; 288];
                lengths[..144].fill(8);
                lengths[144..256].fill(9);
                lengths[256..280].fill(7);
                lengths[280..].fill(8);
                let literal = Huffman::new(&lengths)?;
                let distance = Huffman::new(&[5; 30])?;
                codes(&mut bits, &literal, &distance, out, size)?;
            }
            2 => {
                let literals = bits.take(5)? as usize + 257;
                let distances = bits.take(5)? as usize + 1;
                let code_lengths = bits.take(4)? as usize + 4;
                if literals > 286 || distances > 30 {
                    return Err("bad dynamic block counts".into());
                }
                const ORDER: [usize; 19] = [
                    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
                ];
                let mut lengths = [0u8; 19];
                for &i in &ORDER[..code_lengths] {
                    lengths[i] = bits.take(3)? as u8;
                }
                let lencode = Huffman::new(&lengths)?;
                let mut lengths = vec![0u8; literals + distances];
                let mut i = 0;
                while i < lengths.len() {
                    let symbol = lencode.decode(&mut bits)?;
                    let (value, repeat) = match symbol {
                        0..=15 => (symbol as u8, 1),
                        16 => (
                            *lengths[..i]
                                .last()
                                .ok_or("repeat with no previous length")?,
                            3 + bits.take(2)? as usize,
                        ),
                        17 => (0, 3 + bits.take(3)? as usize),
                        _ => (0, 11 + bits.take(7)? as usize),
                    };
                    if i + repeat > lengths.len() {
                        return Err("too many code lengths".into());
                    }
                    lengths[i..i + repeat].fill(value);
                    i += repeat;
                }
                if lengths[256] == 0 {
                    return Err("no end-of-block code".into());
                }
                let literal = Huffman::new(&lengths[..literals])?;
                let distance = Huffman::new(&lengths[literals..])?;
                codes(&mut bits, &literal, &distance, out, size)?;
            }
            _ => return Err("invalid deflate block type".into()),
        }
        if last == 1 {
            break;
        }
    }
    // Whole bytes read ahead into the bit buffer belong to what follows.
    Ok(bits.pos - (bits.count / 8) as usize)
}

// ── Gzip and zlib members (RFC 1952, RFC 1950) ──────────────────────

/// The wrapper around a deflate stream.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Compression {
    /// A raw RFC 1951 stream.
    Deflate,
    /// RFC 1950: a two-byte header and an Adler-32 trailer.
    Zlib,
    /// RFC 1952: one or more members, each with a CRC-32 and size trailer.
    Gzip,
}

// Cap total decoded bytes across all concatenated members.
const MAX_OUTPUT: usize = 1 << 30;

/// Decompress all of `input` in the given format, checking every trailer.
fn decompress(format: Compression, input: &[u8]) -> Result<Vec<u8>, String> {
    match format {
        Compression::Deflate => Ok(inflate_prefix(input, MAX_OUTPUT)?.0),
        Compression::Zlib => zlib_decompress(input),
        Compression::Gzip => gzip_decompress(input),
    }
}

fn zlib_decompress(input: &[u8]) -> Result<Vec<u8>, String> {
    let header = input.get(..2).ok_or("zlib stream ends early")?;
    let (cmf, flg) = (header[0], header[1]);
    if cmf & 0x0f != 8 || cmf >> 4 > 7 || (u16::from(cmf) << 8 | u16::from(flg)) % 31 != 0 {
        return Err("not a zlib stream".into());
    }
    if flg & 0x20 != 0 {
        return Err("zlib preset dictionaries are not supported".into());
    }
    let (out, used) = inflate_prefix(&input[2..], MAX_OUTPUT)?;
    let trailer = input
        .get(2 + used..2 + used + 4)
        .ok_or("zlib stream ends early")?;
    if u32::from_be_bytes(trailer.try_into().expect("four bytes")) != adler32(&out) {
        return Err("zlib Adler-32 check failed".into());
    }
    Ok(out)
}

fn gzip_decompress(input: &[u8]) -> Result<Vec<u8>, String> {
    let mut out = Vec::new();
    let mut pos = 0;
    // Concatenated members decompress to the concatenation of their data.
    loop {
        let member = &input[pos..];
        let header = member.get(..10).ok_or("gzip stream ends early")?;
        if header[0] != 0x1f || header[1] != 0x8b || header[2] != 8 {
            return Err("not a gzip stream".into());
        }
        let flags = header[3];
        let mut at = 10;
        if flags & 0x04 != 0 {
            let extra = member.get(at..at + 2).ok_or("gzip stream ends early")?;
            at += 2 + u16_at(extra, 0) as usize;
        }
        for flag in [0x08, 0x10] {
            if flags & flag != 0 {
                let name = member.get(at..).ok_or("gzip stream ends early")?;
                at += 1 + name
                    .iter()
                    .position(|&b| b == 0)
                    .ok_or("gzip stream ends early")?;
            }
        }
        if flags & 0xe0 != 0 {
            return Err("reserved gzip flags".into());
        }
        if flags & 0x02 != 0 {
            let crc = member.get(at..at + 2).ok_or("gzip header ends early")?;
            if crc32(&member[..at]) as u16 != u16_at(crc, 0) {
                return Err("gzip header CRC check failed".into());
            }
            at += 2;
        }
        let data = member.get(at..).ok_or("gzip stream ends early")?;
        let (block, used) = inflate_prefix(data, MAX_OUTPUT - out.len())?;
        let trailer = data.get(used..used + 8).ok_or("gzip stream ends early")?;
        if u32_at(trailer, 0) != crc32(&block) {
            return Err("gzip CRC-32 check failed".into());
        }
        if u32_at(trailer, 4) != block.len() as u32 {
            return Err("gzip size check failed".into());
        }
        out.extend_from_slice(&block);
        pos += at + used + 8;
        if input.get(pos..pos + 2) != Some(&[0x1f, 0x8b][..]) {
            return Ok(out);
        }
    }
}

fn adler32(bytes: &[u8]) -> u32 {
    let (mut a, mut b) = (1u32, 0u32);
    for chunk in bytes.chunks(5552) {
        for &byte in chunk {
            a += u32::from(byte);
            b += a;
        }
        a %= 65521;
        b %= 65521;
    }
    b << 16 | a
}

fn codes<S: Sink>(
    bits: &mut Bits,
    literal: &Huffman,
    distance: &Huffman,
    out: &mut S,
    size: usize,
) -> Result<(), String> {
    loop {
        let symbol = literal.decode(bits)? as usize;
        if symbol < 256 {
            if out.len() == size {
                return Err("inflated output exceeds limit".into());
            }
            out.push(symbol as u8);
            continue;
        }
        if symbol == 256 {
            return Ok(());
        }
        let symbol = symbol - 257;
        if symbol >= 29 {
            return Err("invalid length code".into());
        }
        let len = LENGTH_BASE[symbol] as usize + bits.take(LENGTH_EXTRA[symbol] as u32)? as usize;
        let symbol = distance.decode(bits)? as usize;
        if symbol >= 30 {
            return Err("invalid distance code".into());
        }
        let back =
            DISTANCE_BASE[symbol] as usize + bits.take(DISTANCE_EXTRA[symbol] as u32)? as usize;
        if back > out.len() {
            return Err("distance reaches before the start of the output".into());
        }
        if out.len() + len > size {
            return Err("inflated output exceeds limit".into());
        }
        // The copy repeats with period BACK, so whole periods already
        // written can be copied at once.
        let start = out.len() - back;
        let mut left = len;
        while left > 0 {
            let chunk = left.min(out.len() - start);
            out.extend_from_within(start..start + chunk);
            left -= chunk;
        }
    }
}
