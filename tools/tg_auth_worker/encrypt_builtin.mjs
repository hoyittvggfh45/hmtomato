// 内置源加密打包：node encrypt_builtin.mjs <明文文件> <输出.bin>
// 密钥从环境变量 SOURCE_KEY（base64 32 字节）读，只进 Worker secret，
// 绝不进仓、绝不进包。格式 nonce(12)+密文+tag(16)，与壳侧
// TgGroupAuth.decryptBuiltinBlob 对应（AES-256-GCM）。
import { readFileSync, writeFileSync } from 'node:fs';

const [input, output] = process.argv.slice(2);
if (!input || !output || !process.env.SOURCE_KEY) {
  console.error('用法: SOURCE_KEY=<base64> node encrypt_builtin.mjs <明文> <输出.bin>');
  process.exit(1);
}
const key = await crypto.subtle.importKey(
  'raw', Buffer.from(process.env.SOURCE_KEY, 'base64'),
  { name: 'AES-GCM' }, false, ['encrypt']);
const nonce = crypto.getRandomValues(new Uint8Array(12));
const ct = await crypto.subtle.encrypt(
  { name: 'AES-GCM', iv: nonce }, key, readFileSync(input));
writeFileSync(output, Buffer.concat([Buffer.from(nonce), Buffer.from(ct)]));
console.log(`已加密 ${input} -> ${output}`);
