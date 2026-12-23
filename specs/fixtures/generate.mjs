// Regenerate the static PNGs from their exact RGBA8 samples with Node 24.
import { writeFileSync } from 'node:fs';
import { crc32, deflateSync } from 'node:zlib';

function word(n) {
  const b = Buffer.alloc(4);
  b.writeUInt32BE(n);
  return b;
}

function chunk(name, data) {
  const chunkData = Buffer.concat([Buffer.from(name), data]);
  return Buffer.concat([word(data.length), chunkData, word(crc32(chunkData))]);
}

const signature = Buffer.from('89504e470d0a1a0a', 'hex');
function header(width, height) {
  const ihdr = Buffer.concat([word(width), word(height), Buffer.from([8, 6, 0, 0, 0])]);
  return Buffer.concat([signature, chunk('IHDR', ihdr)]);
}

const samples = Buffer.from('ff0000ff 00000000 00ff0080 0000ffff ffffff40 ffff00ff'.replaceAll(' ', ''), 'hex');
function png(width, height, level = 0, pixels = samples) {
  const rows = [];
  for (let y = 0; y < height; y++) {
    rows.push(Buffer.from([0]), pixels.subarray(y * width * 4, (y + 1) * width * 4));
  }
  return Buffer.concat([
    header(width, height),
    chunk('IDAT', deflateSync(Buffer.concat(rows), { level })),
    chunk('IEND', Buffer.alloc(0)),
  ]);
}

// Four colored quadrants with a transparent rectangle in the middle fifth.
function patterned(width, height) {
  const pixels = Buffer.alloc(width * height * 4);
  const red = Buffer.from('ff0000ff', 'hex');
  const green = Buffer.from('00ff0080', 'hex');
  const blue = Buffer.from('0000ff40', 'hex');
  const yellow = Buffer.from('ffff00ff', 'hex');
  for (let y = 0; y < height; y++) {
    const row = pixels.subarray(y * width * 4, (y + 1) * width * 4);
    row.fill(y < height / 2 ? red : blue, 0, row.length / 2);
    row.fill(y < height / 2 ? green : yellow, row.length / 2);
    if (y >= height * 2 / 5 && y < height * 3 / 5) {
      row.fill(0, row.length * 2 / 5, row.length * 3 / 5);
    }
  }
  return png(width, height, 9, pixels);
}

const files = {
  'tiny.png': png(1, 1, 9),
  'corners.png': png(3, 2),
  'portrait.png': png(2, 3),
  'corners.rgba': samples,
  'corrupt.png': signature,
  'oversize.png': header(100000, 100000),
  'landscape.png': patterned(3000, 1500),
  'upright.png': patterned(1500, 3000),
  'small.png': patterned(640, 480),
};
for (const [name, data] of Object.entries(files)) {
  writeFileSync(new URL(name, import.meta.url), data);
}
