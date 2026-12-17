use crate::canvas::StrokePoint;
use thiserror::Error;

const MAGIC: [u8; 4] = *b"PST1";
/// Spatial quantization scale: 20 units per PDF pt (0.05 pt resolution).
const POS_SCALE: f32 = 20.0;
const PRESSURE_MAX: f32 = 4095.0;
const TILT_SCALE: f32 = 127.0 / std::f32::consts::FRAC_PI_2;

#[derive(Debug, Error)]
pub enum StrokeCodecError {
    #[error("invalid stroke binary header")]
    InvalidHeader,
    #[error("unexpected end of stroke binary buffer")]
    UnexpectedEof,
}

fn write_varint_u32(out: &mut Vec<u8>, mut v: u32) {
    loop {
        let mut b = (v & 0x7F) as u8;
        v >>= 7;
        if v != 0 {
            b |= 0x80;
        }
        out.push(b);
        if v == 0 {
            break;
        }
    }
}

fn read_varint_u32(buf: &[u8], pos: &mut usize) -> Result<u32, StrokeCodecError> {
    let mut shift = 0u32;
    let mut acc = 0u32;
    loop {
        if *pos >= buf.len() {
            return Err(StrokeCodecError::UnexpectedEof);
        }
        let b = buf[*pos];
        *pos += 1;
        acc |= ((b & 0x7F) as u32) << shift;
        if (b & 0x80) == 0 {
            return Ok(acc);
        }
        shift += 7;
        if shift >= 35 {
            return Err(StrokeCodecError::InvalidHeader);
        }
    }
}

#[inline]
fn zigzag_encode(v: i32) -> u32 {
    ((v << 1) ^ (v >> 31)) as u32
}

#[inline]
fn zigzag_decode(v: u32) -> i32 {
    ((v >> 1) as i32) ^ (-((v & 1) as i32))
}

/// Encode ink points into a compact binary payload (~6–8 bytes/point).
/// Keeps per-stroke CRDT updates tiny and O(1) inside Loro maps.
pub fn encode_stroke_points(points: &[StrokePoint]) -> Vec<u8> {
    let mut out = Vec::with_capacity(8 + points.len() * 7);
    out.extend_from_slice(&MAGIC);
    write_varint_u32(&mut out, points.len() as u32);

    let mut prev_x = 0i32;
    let mut prev_y = 0i32;
    let mut prev_p = 0i32;

    for pt in points {
        let qx = (pt.x * POS_SCALE).round() as i32;
        let qy = (pt.y * POS_SCALE).round() as i32;
        let qp = (pt.pressure.clamp(0.0, 1.0) * PRESSURE_MAX).round() as i32;
        let qtx = (pt.tilt_x.clamp(-std::f32::consts::FRAC_PI_2, std::f32::consts::FRAC_PI_2)
            * TILT_SCALE)
            .round() as i8;
        let qty = (pt.tilt_y.clamp(-std::f32::consts::FRAC_PI_2, std::f32::consts::FRAC_PI_2)
            * TILT_SCALE)
            .round() as i8;

        write_varint_u32(&mut out, zigzag_encode(qx - prev_x));
        write_varint_u32(&mut out, zigzag_encode(qy - prev_y));
        write_varint_u32(&mut out, zigzag_encode(qp - prev_p));
        out.push(qtx as u8);
        out.push(qty as u8);
        write_varint_u32(&mut out, pt.dt_ms as u32);

        prev_x = qx;
        prev_y = qy;
        prev_p = qp;
    }

    out
}

pub fn decode_stroke_points(buf: &[u8]) -> Result<Vec<StrokePoint>, StrokeCodecError> {
    if buf.len() < 5 || buf[0..4] != MAGIC {
        return Err(StrokeCodecError::InvalidHeader);
    }
    let mut pos = 4usize;
    let count = read_varint_u32(buf, &mut pos)? as usize;
    let mut points = Vec::with_capacity(count);

    let mut prev_x = 0i32;
    let mut prev_y = 0i32;
    let mut prev_p = 0i32;

    for _ in 0..count {
        let dx = zigzag_decode(read_varint_u32(buf, &mut pos)?);
        let dy = zigzag_decode(read_varint_u32(buf, &mut pos)?);
        let dp = zigzag_decode(read_varint_u32(buf, &mut pos)?);
        if pos + 2 > buf.len() {
            return Err(StrokeCodecError::UnexpectedEof);
        }
        let qtx = buf[pos] as i8;
        let qty = buf[pos + 1] as i8;
        pos += 2;
        let dt_ms = read_varint_u32(buf, &mut pos)?.min(u16::MAX as u32) as u16;

        prev_x += dx;
        prev_y += dy;
        prev_p += dp;

        points.push(StrokePoint {
            x: prev_x as f32 / POS_SCALE,
            y: prev_y as f32 / POS_SCALE,
            pressure: (prev_p as f32 / PRESSURE_MAX).clamp(0.0, 1.0),
            tilt_x: qtx as f32 / TILT_SCALE,
            tilt_y: qty as f32 / TILT_SCALE,
            dt_ms,
        });
    }

    Ok(points)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip_stroke_codec_accuracy_and_compactness() {
        let mut pts = Vec::new();
        for i in 0..200 {
            pts.push(StrokePoint {
                x: -120.0 + i as f32 * 2.35,
                y: 45.2 + (i as f32 * 0.1).sin() * 18.0,
                pressure: (0.2 + (i as f32 / 250.0)).min(1.0),
                tilt_x: 0.25,
                tilt_y: -0.15,
                dt_ms: 8,
            });
        }

        let encoded = encode_stroke_points(&pts);
        // Compact: under 10 bytes per point
        assert!(
            encoded.len() < pts.len() * 10,
            "encoded too large: {} bytes",
            encoded.len()
        );

        let decoded = decode_stroke_points(&encoded).unwrap();
        assert_eq!(decoded.len(), pts.len());
        for (a, b) in pts.iter().zip(decoded.iter()) {
            assert!((a.x - b.x).abs() <= 0.06);
            assert!((a.y - b.y).abs() <= 0.06);
            assert!((a.pressure - b.pressure).abs() <= 0.002);
            assert!((a.tilt_x - b.tilt_x).abs() <= 0.02);
            assert!((a.tilt_y - b.tilt_y).abs() <= 0.02);
            assert_eq!(a.dt_ms, b.dt_ms);
        }
    }
}
