use std::io;

pub fn compress(data: &[u8], level: i32) -> io::Result<Vec<u8>> {
    zstd::encode_all(data, level)
}

pub fn decompress(frame: &[u8]) -> io::Result<Vec<u8>> {
    zstd::decode_all(frame)
}

#[cfg(test)]
mod tests {
    use super::*;

    const ZSTD_MAGIC: [u8; 4] = [0x28, 0xb5, 0x2f, 0xfd];

    #[test]
    fn round_trips_through_the_c_library() {
        let input = b"owned tools ".repeat(4096);
        let frame = compress(&input, 19).expect("zstd compresses the input");
        assert_eq!(frame[..4], ZSTD_MAGIC);
        assert!(frame.len() < input.len() / 100, "{} bytes compressed to {}", input.len(), frame.len());
        assert_eq!(decompress(&frame).expect("zstd decompresses its own frame"), input);
    }

    #[test]
    fn rejects_a_corrupt_frame() {
        let mut frame = compress(b"payload", 3).expect("zstd compresses the input");
        frame[0] ^= 0xff;
        assert!(decompress(&frame).is_err());
    }
}
