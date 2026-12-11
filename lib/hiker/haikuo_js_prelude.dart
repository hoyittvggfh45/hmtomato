import 'dart:convert';

import 'haikuo_runtime_html.dart';
import 'haikuo_ticket.dart';

/// 海阔二期（壳内一体化）的 QuickJS 垫片与驱动组装。
///
/// 一期运行时在 WebView 里跑规则；二期把声明式规则搬到安卓
/// QuickJS 桥（`JsBridge.evalRaw`）里直跑：原生全局已有海阔形状
/// 的同步 `fetch/request/get/post/pdfa/pdfh/pd/setResult`，本文件
/// 补上 WebView 运行时才有的那层 API（fetch 的 options 形态、
/// `$().lazyRule`、`getCryptoJS`、变量存储等），并把每次调用组装
/// 成一支完整脚本：存原生引用 → CryptoJS 工厂 → 垫片 → 本次
/// 全局（MY_URL 等）→ preRule → 规则脚本 → 结果信封回传。
///
/// 信封：垫片的 setResult 只记账，脚本尾统一经原生 setResult
/// 回传 `{__hkEnvelope:1, items, vars, lazy}`，Dart 侧拆封。

/// 从一期运行时 HTML 里抽出 CryptoJS 工厂原文（标记之间，含
/// `var CryptoJS = __cryptoJSFactory();` 与 `getCryptoJS()` 定义），
/// 保证二期与一期用同一份 CryptoJS 实现，不另抄一份。
String haikuoCryptoFactorySource() {
  const startFn = 'function __cryptoJSFactory()';
  const endMarker = '// __CRYPTOJS_FACTORY_END__';
  final start = haikuoRuntimeHtml.indexOf(startFn);
  final end = haikuoRuntimeHtml.indexOf(endMarker);
  if (start < 0 || end < 0 || end <= start) return '';
  return haikuoRuntimeHtml.substring(start, end).trim();
}

/// 海阔垫片（JS）：在原生全局之上补齐声明式规则常用 API。
///
/// 全部用赋值不用函数声明：原生全局（fetch/request/setResult…）
/// 必须先被驱动存进 `__HK_NATIVE`，函数声明会提升、抢在存档
/// 之前覆盖原生引用。垫片里出现的 `__HK_*` 都由驱动注入。
const String haikuoJsPrelude = r'''
// ---------- 基础别名与摘要钩子（CryptoJS 工厂的外部依赖） ----------
var window = globalThis;
function __hkHexToBytes(hex) {
  var clean = String(hex || '').replace(/[^0-9a-fA-F]/g, '');
  var out = [];
  for (var i = 0; i + 1 < clean.length; i += 2) out.push(parseInt(clean.substr(i, 2), 16));
  return out;
}
function __hkBytesToHex(bytes) {
  var s = '';
  for (var i = 0; i < bytes.length; i++) {
    var h = (bytes[i] & 255).toString(16);
    s += h.length < 2 ? '0' + h : h;
  }
  return s;
}
function __hkSha1(bytes) {
  var H = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0];
  var ml = bytes.length;
  var bitLenHi = Math.floor(ml / 0x20000000), bitLenLo = (ml << 3) >>> 0;
  var data = bytes.slice();
  data.push(0x80);
  while (data.length % 64 !== 56) data.push(0);
  data.push((bitLenHi >>> 24) & 255, (bitLenHi >>> 16) & 255, (bitLenHi >>> 8) & 255, bitLenHi & 255,
            (bitLenLo >>> 24) & 255, (bitLenLo >>> 16) & 255, (bitLenLo >>> 8) & 255, bitLenLo & 255);
  var W = new Array(80);
  function rol(x, n) { return ((x << n) | (x >>> (32 - n))) | 0; }
  for (var off = 0; off < data.length; off += 64) {
    for (var t = 0; t < 16; t++) {
      W[t] = ((data[off + t * 4] << 24) | (data[off + t * 4 + 1] << 16) |
              (data[off + t * 4 + 2] << 8) | data[off + t * 4 + 3]) | 0;
    }
    for (var t2 = 16; t2 < 80; t2++) W[t2] = rol(W[t2 - 3] ^ W[t2 - 8] ^ W[t2 - 14] ^ W[t2 - 16], 1);
    var a = H[0], b = H[1], c = H[2], d = H[3], e = H[4];
    for (var i = 0; i < 80; i++) {
      var f, k;
      if (i < 20) { f = (b & c) | (~b & d); k = 0x5A827999; }
      else if (i < 40) { f = b ^ c ^ d; k = 0x6ED9EBA1; }
      else if (i < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8F1BBCDC; }
      else { f = b ^ c ^ d; k = 0xCA62C1D6; }
      var tmp = (rol(a, 5) + f + e + k + W[i]) | 0;
      e = d; d = c; c = rol(b, 30); b = a; a = tmp;
    }
    H[0] = (H[0] + a) | 0; H[1] = (H[1] + b) | 0; H[2] = (H[2] + c) | 0;
    H[3] = (H[3] + d) | 0; H[4] = (H[4] + e) | 0;
  }
  var out = [];
  for (var j = 0; j < 5; j++) {
    out.push((H[j] >>> 24) & 255, (H[j] >>> 16) & 255, (H[j] >>> 8) & 255, H[j] & 255);
  }
  return out;
}
var __hkSha256K = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
];
function __hkSha256(bytes) {
  var H = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
  var ml = bytes.length;
  var bitLenHi = Math.floor(ml / 0x20000000), bitLenLo = (ml << 3) >>> 0;
  var data = bytes.slice();
  data.push(0x80);
  while (data.length % 64 !== 56) data.push(0);
  data.push((bitLenHi >>> 24) & 255, (bitLenHi >>> 16) & 255, (bitLenHi >>> 8) & 255, bitLenHi & 255,
            (bitLenLo >>> 24) & 255, (bitLenLo >>> 16) & 255, (bitLenLo >>> 8) & 255, bitLenLo & 255);
  var W = new Array(64);
  function rr(x, n) { return ((x >>> n) | (x << (32 - n))) | 0; }
  for (var off = 0; off < data.length; off += 64) {
    for (var t = 0; t < 16; t++) {
      W[t] = ((data[off + t * 4] << 24) | (data[off + t * 4 + 1] << 16) |
              (data[off + t * 4 + 2] << 8) | data[off + t * 4 + 3]) | 0;
    }
    for (var t2 = 16; t2 < 64; t2++) {
      var s0 = rr(W[t2 - 15], 7) ^ rr(W[t2 - 15], 18) ^ (W[t2 - 15] >>> 3);
      var s1 = rr(W[t2 - 2], 17) ^ rr(W[t2 - 2], 19) ^ (W[t2 - 2] >>> 10);
      W[t2] = (W[t2 - 16] + s0 + W[t2 - 7] + s1) | 0;
    }
    var a = H[0], b = H[1], c = H[2], d = H[3], e = H[4], f = H[5], g = H[6], h = H[7];
    for (var i = 0; i < 64; i++) {
      var S1 = rr(e, 6) ^ rr(e, 11) ^ rr(e, 25);
      var ch = (e & f) ^ (~e & g);
      var t1 = (h + S1 + ch + __hkSha256K[i] + W[i]) | 0;
      var S0 = rr(a, 2) ^ rr(a, 13) ^ rr(a, 22);
      var mj = (a & b) ^ (a & c) ^ (b & c);
      var t2 = (S0 + mj) | 0;
      h = g; g = f; f = e; e = (d + t1) | 0; d = c; c = b; b = a; a = (t1 + t2) | 0;
    }
    H[0] = (H[0] + a) | 0; H[1] = (H[1] + b) | 0; H[2] = (H[2] + c) | 0; H[3] = (H[3] + d) | 0;
    H[4] = (H[4] + e) | 0; H[5] = (H[5] + f) | 0; H[6] = (H[6] + g) | 0; H[7] = (H[7] + h) | 0;
  }
  var out = [];
  for (var j = 0; j < 8; j++) {
    out.push((H[j] >>> 24) & 255, (H[j] >>> 16) & 255, (H[j] >>> 8) & 255, H[j] & 255);
  }
  return out;
}
var __hkSha512K = [
  '428a2f98d728ae22', '7137449123ef65cd', 'b5c0fbcfec4d3b2f', 'e9b5dba58189dbbc',
  '3956c25bf348b538', '59f111f1b605d019', '923f82a4af194f9b', 'ab1c5ed5da6d8118',
  'd807aa98a3030242', '12835b0145706fbe', '243185be4ee4b28c', '550c7dc3d5ffb4e2',
  '72be5d74f27b896f', '80deb1fe3b1696b1', '9bdc06a725c71235', 'c19bf174cf692694',
  'e49b69c16ef14ad2', 'efbe4786384f25e3', '0fc19dc68b8cd5b5', '240ca1cc77ac9c65',
  '2de92c6f592b0275', '4a7484aa6ea6e483', '5cb0a9dcbd41fbd4', '76f988da831153b5',
  '983e5152ee66dfab', 'a831c66d2db43210', 'b00327c898fb213f', 'bf597fc7beef0ee4',
  'c6e00bf33da88fc2', 'd5a79147930aa725', '06ca6351e003826f', '142929670a0e6e70',
  '27b70a8546d22ffc', '2e1b21385c26c926', '4d2c6dfc5ac42aed', '53380d139d95b3df',
  '650a73548baf63de', '766a0abb3c77b2a8', '81c2c92e47edaee6', '92722c851482353b',
  'a2bfe8a14cf10364', 'a81a664bbc423001', 'c24b8b70d0f89791', 'c76c51a30654be30',
  'd192e819d6ef5218', 'd69906245565a910', 'f40e35855771202a', '106aa07032bbd1b8',
  '19a4c116b8d2d0c8', '1e376c085141ab53', '2748774cdf8eeb99', '34b0bcb5e19b48a8',
  '391c0cb3c5c95a63', '4ed8aa4ae3418acb', '5b9cca4f7763e373', '682e6ff3d6b2b8a3',
  '748f82ee5defb2fc', '78a5636f43172f60', '84c87814a1f0ab72', '8cc702081a6439ec',
  '90befffa23631e28', 'a4506cebde82bde9', 'bef9a3f7b2c67915', 'c67178f2e372532b',
  'ca273eceea26619c', 'd186b8c721c0c207', 'eada7dd6cde0eb1e', 'f57d4f7fee6ed178',
  '06f067aa72176fba', '0a637dc5a2c898a6', '113f9804bef90dae', '1b710b35131c471b',
  '28db77f523047d84', '32caab7b40c72493', '3c9ebe0a15c9bebc', '431d67c49c100d4c',
  '4cc5d4becb3e42b6', '597f299cfc657e2a', '5fcb6fab3ad6faec', '6c44198c4a475817'
].map(function (h) { return BigInt('0x' + h); });
function __hkSha512(bytes) {
  if (typeof BigInt === 'undefined') return [];
  var M = (BigInt(1) << BigInt(64)) - BigInt(1);
  function rr(x, n) { n = BigInt(n); return ((x >> n) | (x << (BigInt(64) - n))) & M; }
  var H = [
    '6a09e667f3bcc908', 'bb67ae8584caa73b', '3c6ef372fe94f82b', 'a54ff53a5f1d36f1',
    '510e527fade682d1', '9b05688c2b3e6c1f', '1f83d9abfb41bd6b', '5be0cd19137e2179'
  ].map(function (h) { return BigInt('0x' + h); });
  var ml = bytes.length;
  var data = bytes.slice();
  data.push(0x80);
  while (data.length % 128 !== 112) data.push(0);
  var bitLen = BigInt(ml) * BigInt(8);
  for (var i = 15; i >= 0; i--) { data.push(Number((bitLen >> BigInt(i * 8)) & BigInt(255))); }
  var W = new Array(80);
  for (var off = 0; off < data.length; off += 128) {
    for (var t = 0; t < 16; t++) {
      var v = BigInt(0);
      for (var b = 0; b < 8; b++) v = (v << BigInt(8)) | BigInt(data[off + t * 8 + b]);
      W[t] = v;
    }
    for (var t2 = 16; t2 < 80; t2++) {
      var s0 = rr(W[t2 - 15], 1) ^ rr(W[t2 - 15], 8) ^ (W[t2 - 15] >> BigInt(7));
      var s1 = rr(W[t2 - 2], 19) ^ rr(W[t2 - 2], 61) ^ (W[t2 - 2] >> BigInt(6));
      W[t2] = (W[t2 - 16] + s0 + W[t2 - 7] + s1) & M;
    }
    var a = H[0], b2 = H[1], c = H[2], d = H[3], e = H[4], f = H[5], g = H[6], h = H[7];
    for (var i2 = 0; i2 < 80; i2++) {
      var S1 = rr(e, 28) ^ rr(e, 34) ^ rr(e, 39);
      var ch = (e & f) ^ ((~e & M) & g);
      var t1 = (h + S1 + ch + __hkSha512K[i2] + W[i2]) & M;
      var S0 = rr(a, 28) ^ rr(a, 34) ^ rr(a, 39);
      var mj = (a & b2) ^ (a & c) ^ (b2 & c);
      var t2b = (S0 + mj) & M;
      h = g; g = f; f = e; e = (d + t1) & M; d = c; c = b2; b2 = a; a = (t1 + t2b) & M;
    }
    H[0] = (H[0] + a) & M; H[1] = (H[1] + b2) & M; H[2] = (H[2] + c) & M; H[3] = (H[3] + d) & M;
    H[4] = (H[4] + e) & M; H[5] = (H[5] + f) & M; H[6] = (H[6] + g) & M; H[7] = (H[7] + h) & M;
  }
  var out = [];
  for (var j = 0; j < 8; j++) {
    for (var b3 = 7; b3 >= 0; b3--) out.push(Number((H[j] >> BigInt(b3 * 8)) & BigInt(255)));
  }
  return out;
}
function __hkHashBytes(op, bytes) {
  if (op === 'sha1') return __hkSha1(bytes);
  if (op === 'sha256') return __hkSha256(bytes);
  if (op === 'sha512') return __hkSha512(bytes);
  return [];
}
function __hkHmacBytes(op, keyBytes, msgBytes) {
  var blockSize = op === 'sha512' ? 128 : 64;
  var key = keyBytes.slice();
  if (key.length > blockSize) key = __hkHashBytes(op, key);
  while (key.length < blockSize) key.push(0);
  var ipad = [], opad = [];
  for (var i = 0; i < blockSize; i++) { ipad.push(key[i] ^ 0x36); opad.push(key[i] ^ 0x5c); }
  var inner = __hkHashBytes(op, ipad.concat(msgBytes));
  return __hkHashBytes(op, opad.concat(inner));
}
globalThis.__haikuoHash = function (op, hexText, isHex) {
  var bytes = isHex ? __hkHexToBytes(hexText) : __hkHexToBytes(__hkBytesToHex(String(hexText || '').split('').map(function (c) { return c.charCodeAt(0) & 255; })));
  if (op === 'md5') return '';
  return __hkBytesToHex(__hkHashBytes(op, bytes));
};
globalThis.__haikuoHmac = function (op, keyHex, msgHex) {
  if (op === 'md5') return '';
  return __hkBytesToHex(__hkHmacBytes(op, __hkHexToBytes(keyHex), __hkHexToBytes(msgHex)));
};
globalThis.__haikuoPbkdf2 = function (pwHex, saltHex, iterations, keyBytes, hash) {
  var op = hash || 'sha1';
  if (op === 'md5') return '';
  var pw = __hkHexToBytes(pwHex), salt = __hkHexToBytes(saltHex);
  var out = [];
  var block = 1;
  while (out.length < keyBytes) {
    var msg = salt.concat([(block >>> 24) & 255, (block >>> 16) & 255, (block >>> 8) & 255, block & 255]);
    var u = __hkHmacBytes(op, pw, msg);
    var t = u.slice();
    for (var i = 1; i < iterations; i++) {
      u = __hkHmacBytes(op, pw, u);
      for (var j = 0; j < t.length; j++) t[j] ^= u[j];
    }
    out = out.concat(t);
    block++;
  }
  return __hkBytesToHex(out.slice(0, keyBytes));
};

// ---------- 结果记账（原生 setResult 由驱动在尾部统一回传信封） ----------
var __HK_RESULT = undefined;
var __HK_RESULT_SET = false;
function __hkUnpackItems(items) {
  if (items && !Array.isArray(items) && Array.isArray(items.data)) return items.data;
  return items;
}
setResult = function (items) { __HK_RESULT_SET = true; __HK_RESULT = __hkUnpackItems(items); };
setHomeResult = setResult;
setSearchResult = setResult;
addResult = function (items) {
  var list = __hkUnpackItems(items);
  if (!Array.isArray(list)) list = list ? [list] : [];
  if (!__HK_RESULT_SET || !Array.isArray(__HK_RESULT)) { __HK_RESULT = list; __HK_RESULT_SET = true; }
  else __HK_RESULT = __HK_RESULT.concat(list);
};
setPreResult = function (items) { __HK_PRE_RESULT = __hkUnpackItems(items); };
// 列表动态操作（桥接检查缺口 6；悦读聚搜页即用）：运行页同款语义，
// 操作对象是当前结果列表 __HK_RESULT（setResult 设定它；
// addItemBefore 等在 setResult 之前调时作用于上一份结果，与官方
// “先有页、后改页”一致）。id 取 extra.id；找不到时 add 插到
// 列表头（运行页同口径）。改动后列表随信封回传。
var __HK_SEARCH_MODE = 0;
getSearchMode = function () { return __HK_SEARCH_MODE; };
setSearchMode = function (m) { __HK_SEARCH_MODE = m ? 1 : 0; };
function __hkItemId(it) { return (it && it.extra && it.extra.id !== undefined && it.extra.id !== null) ? String(it.extra.id) : ''; }
function __hkItemCls(it) { return (it && it.extra && it.extra.cls) ? String(it.extra.cls) : ''; }
function __hkList() {
  if (!Array.isArray(__HK_RESULT)) __HK_RESULT = [];
  __HK_RESULT_SET = true;
  return __HK_RESULT;
}
updateItem = function (id, patch) {
  var list = __hkList();
  for (var i = 0; i < list.length; i++) {
    if (__hkItemId(list[i]) === String(id)) {
      var next = {};
      var old = list[i];
      for (var k in old) {
        if (Object.prototype.hasOwnProperty.call(old, k)) next[k] = old[k];
      }
      if (patch) {
        for (var pk in patch) {
          if (Object.prototype.hasOwnProperty.call(patch, pk)) next[pk] = patch[pk];
        }
      }
      list[i] = next;
      return true;
    }
  }
  return false;
};
deleteItem = function (ids) {
  var list = Array.isArray(ids) ? ids.map(String) : [String(ids)];
  var cur = __hkList();
  var kept = [];
  for (var i = 0; i < cur.length; i++) {
    if (list.indexOf(__hkItemId(cur[i])) < 0) kept.push(cur[i]);
  }
  __HK_RESULT = kept;
};
deleteItemByCls = function (cls) {
  var wanted = String(cls || '').split(/\s+/).filter(function (s) { return s; });
  var cur = __hkList();
  var kept = [];
  for (var i = 0; i < cur.length; i++) {
    var classes = __hkItemCls(cur[i]).split(/\s+/);
    var drop = false;
    for (var j = 0; j < wanted.length; j++) {
      if (classes.indexOf(wanted[j]) >= 0) { drop = true; break; }
    }
    if (!drop) kept.push(cur[i]);
  }
  __HK_RESULT = kept;
};
addItemAfter = function (id, items) {
  var list = Array.isArray(items) ? items : [items];
  var cur = __hkList();
  var idx = -1;
  for (var i = 0; i < cur.length; i++) {
    if (__hkItemId(cur[i]) === String(id)) { idx = i; break; }
  }
  var at = idx >= 0 ? idx + 1 : cur.length;
  for (var j = list.length - 1; j >= 0; j--) cur.splice(at, 0, list[j]);
};
addItemBefore = function (id, items) {
  var list = Array.isArray(items) ? items : [items];
  var cur = __hkList();
  var idx = -1;
  for (var i = 0; i < cur.length; i++) {
    if (__hkItemId(cur[i]) === String(id)) { idx = i; break; }
  }
  var at = idx >= 0 ? idx : 0;
  for (var j = list.length - 1; j >= 0; j--) cur.splice(at, 0, list[j]);
};
findItem = function (id) {
  var cur = Array.isArray(__HK_RESULT) ? __HK_RESULT : [];
  for (var i = 0; i < cur.length; i++) {
    if (__hkItemId(cur[i]) === String(id)) return cur[i];
  }
  return null;
};
findItemsByCls = function (cls) {
  var wanted = String(cls || '').split(/\s+/).filter(function (s) { return s; });
  var cur = Array.isArray(__HK_RESULT) ? __HK_RESULT : [];
  var out = [];
  for (var i = 0; i < cur.length; i++) {
    var classes = __hkItemCls(cur[i]).split(/\s+/);
    var ok = wanted.length > 0;
    for (var j = 0; j < wanted.length; j++) {
      if (classes.indexOf(wanted[j]) < 0) { ok = false; break; }
    }
    if (ok) out.push(cur[i]);
  }
  return out;
};
setPage = function () {};
refreshPage = function () {};
// showLoading/hideLoading：官方宿主全屏加载遮罩（18AV preRule 首行即用）。
// 三期单次求值无页面：空实现（与 setPage/refreshPage 同口径）。
// 运行页（WebView）有真实现，此处只防规则调它炸掉整支脚本。
showLoading = function (text) {};
hideLoading = function () {};
// fetchCodeByWebView/fcbw：官方 WebView 取码（18AV preRule 动态域名分支、
// 海角网(新) 即用）。三期无 WebView：退化成普通 fetch（取不到 WebView
// 渲染后源码时回空串，与取码失败同一结果，不炸脚本）。
fetchCodeByWebView = function (url, opt) { try { return fetch(url, opt); } catch (e) { return ''; } };
fcbw = fetchCodeByWebView;
// getResCode：官方取当前页正文（吾爱破解 find_rule 首行即用；第一小说
// find_rule 有 try/catch 兜底）。运行页口径是取 MY_URL 当页；三期同口径。
getResCode = function () { try { return fetch(typeof MY_URL !== 'undefined' ? MY_URL : ''); } catch (e) { return ''; } };
// buildUrl：官方拼查询串（Av大聚合 find_rule 即用）。运行页同款实现。
buildUrl = function (url, params) {
  var base = String(url || '');
  if (!params) return base;
  var qs = [];
  if (typeof params === 'string') return base + (base.indexOf('?') >= 0 ? '&' : '?') + params;
  for (var k in params) {
    if (Object.prototype.hasOwnProperty.call(params, k)) {
      qs.push(encodeURIComponent(k) + '=' + encodeURIComponent(String(params[k])));
    }
  }
  if (!qs.length) return base;
  return base + (base.indexOf('?') >= 0 ? '&' : '?') + qs.join('&');
};
// fetchCache/requireCache：官方远程模块缓存取数（海角网(新)、蘑菇视频
// 即用；运行页里 fetchCache 还撞了同名缓存对象，见 haikuo_runtime_html
// 的同名修复）。三期无持久模块缓存：fetchCache 退化成普通 fetch；
// requireCache 取回即在全局求值（运行页同口径 (0, eval)）。
fetchCache = function (url, hours, opts) { try { return fetch(url, opts || {}); } catch (e) { return ''; } };
requireCache = function (url, hours) { var text = fetchCache(url, hours); if (text) { try { (0, eval)(text); } catch (e) {} } return text; };
// 别名（运行页 API 导出同款）：fc = fetchCache、rc = requireCache。
fc = fetchCache;
rc = requireCache;

// ---------- 网络：fetch/request 补齐海阔形态（原生只回正文） ----------
function __hkMergeHeaders(headers) {
  var out = {};
  if (headers && typeof headers === 'object') {
    for (var k in headers) { if (Object.prototype.hasOwnProperty.call(headers, k)) out[k] = headers[k]; }
  }
  if (typeof __HK_UA !== 'undefined' && __HK_UA) {
    var hasUa = false;
    for (var k2 in out) { if (k2.toLowerCase() === 'user-agent') { hasUa = true; break; } }
    if (!hasUa) out['User-Agent'] = __HK_UA;
  }
  return out;
}
// fypage 多步链式算式（官方 CommonParser/HttpParser 口径，规格 §3）：
// fypage@<op1>@<op2>@...@<后缀>，从当前页出发按 + - * / 顺序执行
// （除法向零取整），末段为字面后缀；无算符的段忽略；除零与非数字
// 段跳过不算（官方遇此抛错，壳内不让整条地址崩掉）。先于裸 fypage
// 替换，否则裸替换会把带 @ 的形态截断。
// 与旧两形态不等价：fypage@-1@*20@ 旧值 -1,19,39，现 0,20,40；
// fypage@0@*20@ 旧值 0,20,40，现 20,40,60。
function __hkExpandFypage(out, page) {
  var p = Number(page || 1) || 1;
  return String(out || '').replace(/fypage@((?:(?!fypage@)[^\s;])*)/g, function (m, body) {
    var parts = String(body || '').split('@');
    var v = p;
    for (var i = 0; i < parts.length - 1; i++) {
      var t = parts[i];
      var op = t.charAt(0);
      if (op !== '+' && op !== '-' && op !== '*' && op !== '/') continue;
      var num = t.substring(1);
      if (!/^\d+$/.test(num)) continue;
      var n = Number(num);
      if (op === '+') v = v + n;
      else if (op === '-') v = v - n;
      else if (op === '*') v = v * n;
      else if (op === '/' && n !== 0) v = Math.trunc(v / n);
    }
    return String(Math.trunc(v)) + parts[parts.length - 1];
  });
}
function __hkSubstituteFetchUrl(url) {
  // 与一期 substituteTemplates 同口径的常用部分：模板占位在
  // fetch 时按当前分类/页码代入（分段形态的 MY_URL 不走这里）。
  var out = String(url || '');
  if (/^(hiker|js|data|file|blob):/i.test(out)) return out;
  var ctx = (typeof __HK_CTX !== 'undefined' && __HK_CTX) || {};
  var page = Number(ctx.page || 1) || 1;
  var fp = /\[firstPage=([^\]]*)\]/.exec(out);
  if (fp) {
    if (page === 1) out = fp[1];
    else out = out.replace(/\[firstPage=[^\]]*\]/, '');
  }
  out = __hkExpandFypage(out, page);
  out = out.replace(/\bfypage\b/g, String(page));
  out = out.replace(/\bfyclass\b/g, String(ctx.cls || ''));
  out = out.replace(/\bfyarea\b/g, String(ctx.area || ''));
  out = out.replace(/\bfyyear\b/g, String(ctx.year || ''));
  out = out.replace(/\bfysort\b/g, String(ctx.sort || ''));
  out = out.replace(/fyAll/g, String(ctx.cls || ''));
  out = out.replace(/%%/g, '**');
  if (out.indexOf('**') >= 0) out = out.split('**').join(String(ctx.keyword || ''));
  // ##分类##页 是壳内分段标记，永远不许发给服务器：声明链
  // fetch(MY_URL) 或规则 fetch(带分段尾巴的地址) 时剥掉尾巴，
  // 否则站方对 ## 地址一律回首页，每个分类列表都一样。
  if (/^https?:\/\//i.test(out)) {
    var segAt = out.indexOf('##');
    if (segAt > 0) out = out.substring(0, segAt);
  }
  return out;
}
// 请求体归一（2026-12-06 修「每一集播出来都是同一个内容」）：
// 海阔里 `fetch(url, {method:'POST', body:{deviceId:'h5:…'}})`、
// `post(url, {page:1})` 这种「对象体」写法极常见，原生只收字符串，
// 老实现 `String(body)` 得到的是 "[object Object]"——接口一律 4xx，
// 规则 catch 里退回默认/兜底地址，于是不管点哪一集都播同一条。
// 这里按海阔口径序列化：对象体走 JSON，并补 Content-Type。
function __hkBodyOf(options, headers) {
  var body = options.body;
  if (body === undefined || body === null) return '';
  if (typeof body === 'string') return body;
  if (typeof body === 'object') {
    var hasCt = false;
    for (var k in headers) {
      if (Object.prototype.hasOwnProperty.call(headers, k) &&
          k.toLowerCase() === 'content-type') { hasCt = true; break; }
    }
    if (!hasCt && headers && typeof headers === 'object') {
      headers['Content-Type'] = 'application/json';
    }
    try { return JSON.stringify(body); } catch (e) { return String(body); }
  }
  return String(body);
}
// ;get;UTF-8/GBK;{...} 取数链解析（桥接检查缺口 1）：运行页
// parseUrlSuffix 同口径。生产路原来把整串原样发原生，头/方法/
// 编码全丢。?JsonBody={...} 先抽体（POST 缺省 + JSON 头）；
// ';' 分段：方法 / {头@值&&...} / 编码 / 其余当体；无有效段回原样。
function __hkMatchBrace(text, start) {
  var depth = 0;
  for (var i = start; i < text.length; i++) {
    var c = text.charAt(i);
    if (c === '{') depth++;
    else if (c === '}') { depth--; if (depth === 0) return i; }
  }
  return -1;
}
function __hkEvalJsTransform(code, inputValue) {
  var src = String(code || '');
  try {
    var fn = new Function('input', 'return (' + src + ')');
    var out = fn(inputValue);
    return out === undefined || out === null ? '' : String(out);
  } catch (e1) {
    try {
      var fn2 = new Function('input', src + '\n;return input;');
      var out2 = fn2(inputValue);
      return out2 === undefined || out2 === null ? '' : String(out2);
    } catch (e2) {
      return String(inputValue == null ? '' : inputValue);
    }
  }
}
function __hkParseUrlSuffix(url, opt) {
  var text = String(url || '');
  opt = opt || {};
  var jsonBody = null;
  var jbIdx = text.search(/[?&]JsonBody=\{/);
  if (jbIdx >= 0) {
    var braceStart = text.indexOf('{', jbIdx);
    var braceEnd = __hkMatchBrace(text, braceStart);
    if (braceEnd > braceStart) {
      jsonBody = text.slice(braceStart, braceEnd + 1);
      text = text.slice(0, jbIdx) + text.slice(braceEnd + 1);
    }
  }
  var parts = text.split(';');
  if (parts.length < 2 && jsonBody === null) return { url: text, opt: opt };
  var head = parts[0].replace(/？？/g, '?');
  var method = null;
  var headers = null;
  var body = null;
  var charset = null;
  var valid = jsonBody !== null;
  for (var i = 1; i < parts.length; i++) {
    var seg = parts[i].trim();
    if (/^(get|post|put|delete|head|patch)$/i.test(seg)) {
      method = seg.toUpperCase();
      valid = true;
    } else if (seg.charAt(0) === '{' && seg.slice(-1) === '}') {
      headers = {};
      var inner = seg.slice(1, -1);
      var pairs = inner.split('&&');
      for (var j = 0; j < pairs.length; j++) {
        var at = pairs[j].indexOf('@');
        if (at > 0) {
          var hk = pairs[j].slice(0, at).trim();
          var hv = pairs[j].slice(at + 1).replace(/；；/g, ';');
          if (hv.indexOf('.js:') === 0) hv = __hkEvalJsTransform(hv.slice(4), head);
          if (hk) headers[hk] = hv;
        }
      }
      valid = true;
    } else if (/^(utf-?8|gbk|gb2312|gb18030|big5|iso-?8859-?1)$/i.test(seg)) {
      charset = seg.toLowerCase().replace('utf-8', 'utf8').replace('iso-8859-1', 'latin1');
      valid = true;
    } else if (seg !== '') {
      body = seg;
      valid = true;
    }
  }
  if (!valid) return { url: text, opt: opt };
  var merged = {};
  for (var k in opt) {
    if (Object.prototype.hasOwnProperty.call(opt, k)) merged[k] = opt[k];
  }
  if (method) merged.method = method;
  if (charset && merged.charset === undefined) merged.charset = charset;
  if (headers) {
    merged.headers = {};
    var oh = opt.headers || {};
    for (var hk2 in oh) {
      if (Object.prototype.hasOwnProperty.call(oh, hk2)) merged.headers[hk2] = oh[hk2];
    }
    for (var hk3 in headers) merged.headers[hk3] = headers[hk3];
    // Cookie@ 头同时进 Cookie 罐（桥接检查缺口 2：规则自带 Cookie
    // 跨次调用不断；服务端 Set-Cookie 仍需原生层学，见 __hkCookieStore）。
    __hkCookieFeed(head, headers);
  }
  if (jsonBody !== null) {
    merged.body = jsonBody;
    if (!method && merged.method === undefined) merged.method = 'POST';
    merged.headers = merged.headers || {};
    var hasCt = false;
    for (var hk4 in merged.headers) {
      if (String(hk4).toLowerCase() === 'content-type') hasCt = true;
    }
    if (!hasCt) merged.headers['Content-Type'] = 'application/json';
  } else if (body !== null && merged.body === undefined) {
    merged.body = body;
  }
  return { url: head, opt: merged };
}
// Cookie 罐（桥接检查缺口 2/5 的客户端侧一半）：规则侧 Cookie
// （setCookie() 存、;get;{Cookie@...} 与请求头 Cookie 存）按域
// 持久化进 __HK_VARS['__hk_cookies__']（随信封回传，跨次调用不断
// 会话）。服务端 Set-Cookie 响应头原生层不回，壳内学不到——
// 完整学习需 Kotlin OkHttp 加 CookieJar（另案，未做）。
function __hkCookieHost(url) {
  try {
    var m = /^https?:\/\/([^\/:?#]+)/i.exec(String(url || ''));
    return m ? m[1].toLowerCase() : '';
  } catch (e) { return ''; }
}
function __hkCookieLoad() {
  try {
    var raw = __HK_VARS['__hk_cookies__'];
    if (!raw) return {};
    var d = JSON.parse(raw);
    return (d && typeof d === 'object') ? d : {};
  } catch (e) { return {}; }
}
function __hkCookieSave(store) {
  try { __HK_VARS['__hk_cookies__'] = JSON.stringify(store); } catch (e) {}
}
function __hkCookieStore(host, cookieStr) {
  var h = String(host || '').toLowerCase().replace(/^\./, '');
  if (!h || !cookieStr) return;
  var store = __hkCookieLoad();
  var parts = String(cookieStr).split(';');
  var nv = parts[0].trim();
  var eq = nv.indexOf('=');
  if (eq <= 0) return;
  var name = nv.slice(0, eq).trim();
  var value = nv.slice(eq + 1).trim();
  var domain = h;
  var expired = false;
  for (var i = 1; i < parts.length; i++) {
    var seg = parts[i].trim();
    var sm = /^domain\s*=\s*(.+)$/i.exec(seg);
    if (sm) domain = sm[1].trim().toLowerCase().replace(/^\./, '');
    if (/^expires\s*=/i.test(seg)) {
      var t = Date.parse(seg.split('=')[1] || '');
      if (!isNaN(t) && t < Date.now()) expired = true;
    }
    var mm = /^max-age\s*=\s*(-?\d+)/i.exec(seg);
    if (mm && Number(mm[1]) <= 0) expired = true;
  }
  if (!store[domain]) store[domain] = {};
  if (expired || value === '') delete store[domain][name];
  else store[domain][name] = value;
  if (!Object.keys(store[domain]).length) delete store[domain];
  __hkCookieSave(store);
}
function __hkCookieFeed(url, headers) {
  if (!headers) return;
  for (var k in headers) {
    if (k.toLowerCase() === 'cookie') {
      var host = __hkCookieHost(url);
      var pairs = String(headers[k]).split(';');
      for (var i = 0; i < pairs.length; i++) {
        var p = pairs[i].trim();
        if (p.indexOf('=') > 0) __hkCookieStore(host, p);
      }
    }
  }
}
function __hkCookieHeader(url) {
  var host = __hkCookieHost(url);
  if (!host) return '';
  var store = __hkCookieLoad();
  var out = [];
  for (var d in store) {
    if (host === d || host.slice(-d.length - 1) === '.' + d) {
      for (var n in store[d]) out.push(n + '=' + store[d][n]);
    }
  }
  return out.join('; ');
}
function __hkAttachCookies(url, headers) {
  var jar = __hkCookieHeader(url);
  if (!jar) return headers;
  var out = {};
  for (var k in headers) {
    if (Object.prototype.hasOwnProperty.call(headers, k)) out[k] = headers[k];
  }
  var hasCookie = false;
  for (var k2 in out) {
    if (k2.toLowerCase() === 'cookie') {
      hasCookie = true;
      // 显式 Cookie 头优先：同名以规则写的为准，罐里其余名补上。
      var seen = {};
      var exist = String(out[k2]).split(';');
      for (var i = 0; i < exist.length; i++) {
        var e = exist[i].trim();
        if (e.indexOf('=') > 0) seen[e.slice(0, e.indexOf('=')).trim()] = true;
      }
      var add = [];
      var jp = jar.split(';');
      for (var j = 0; j < jp.length; j++) {
        var pp = jp[j].trim();
        if (pp.indexOf('=') > 0 && !seen[pp.slice(0, pp.indexOf('=')).trim()]) add.push(pp);
      }
      if (add.length) out[k2] = String(out[k2]) + '; ' + add.join('; ');
    }
  }
  if (!hasCookie) out['Cookie'] = jar;
  return out;
}
// getCookie(url)/setCookie(url, cookie)：运行页同款签名（Dart 侧
// /__cookie + HaikuoCookieJar 的客户端等价物，见上）。
getCookie = function (url) {
  return __hkCookieHeader(url || (typeof MY_URL !== 'undefined' ? MY_URL : ''));
};
setCookie = function (url, cookie) {
  __hkCookieStore(__hkCookieHost(url || (typeof MY_URL !== 'undefined' ? MY_URL : '')), cookie || '');
};
function __hkRequest(url, options) {
  options = options || {};
  var target = typeof url === 'object' && url !== null ? String(url.url || '') : String(url || '');
  if (typeof url === 'object' && url !== null) {
    options = Object.assign({}, url, options);
    if (options.url) target = String(options.url);
  }
  target = __hkSubstituteFetchUrl(target);
  // ;get;UTF-8/GBK;{...} 取数链：先解析（方法/编码/头/体），再发网；
  // 不解析时整串原样发原生，站方直接回 404/错误页。
  var __hkSuf = __hkParseUrlSuffix(target, options);
  target = __hkSuf.url;
  options = __hkSuf.opt;
  // hiker:// 系地址本地处理（官方 fetch0：先走 fetchByHiker，
  // 不发网——`hiker://page/*`、`hiker://files/*`、`file://*` 都
  // 在这里消化；其它 hiker:// 地址回 ''，同样不发网）。
  if (/^(hiker|file):\/\//i.test(target)) {
    var local = __hkHikerLocal(target, options);
    if (options.withHeaders) {
      return JSON.stringify({ body: local, headers: {} });
    }
    return local;
  }
  var __hkHeaders = __hkMergeHeaders(options.headers || {});
  // Cookie 罐：按域带上已存 Cookie（规则显式 Cookie 头同名优先）。
  __hkHeaders = __hkAttachCookies(target, __hkHeaders);
  var body = __HK_NATIVE.request({
    url: target,
    method: String(options.method || 'GET').toUpperCase(),
    headers: __hkHeaders,
    body: __hkBodyOf(options, __hkHeaders)
  });
  if (options.withHeaders) {
    // 原生请求层不回响应头：如实给空头表，只带正文（与 idj 运行时
    // 同一已知差异，规则按 body 取数不受影响）。
    return JSON.stringify({ body: body, headers: {} });
  }
  return body;
}
// hiker:// 系本地处理（官方 fetch0 的 fetchByHiker 口径）：
//   hiker://page/<名>[?query] → 子页对象 JSON 串 {name, path, rule}
//     （名剥查询串、按全名/短名查 __HK_PAGES；`js:` 前缀剥掉再回，
//     否则 `eval('js: let …')` 会因 label 后不能跟 let 声明而抛错；
//     本地没有回 ''，不发网）；
//   hiker://files/… / file://… → 当次文件仓内容（不存在回 ''，
//     toHex 时回十六进制）；
//   hiker://assets/… → 官方白名单六项（home.js、beautify.js、
//     crypto-java.js、wasm.js、translate/、localmanager.txt），壳内
//     无这批 assets 文本，一律 ''；
//   hiker://home/bookmark/download/collection/history 等 → 壳内无
//     对应库查询口径，一律 ''（不发网、不编数据）。
function __hkHikerLocal(target, options) {
  var u = String(target || '');
  var low = u.toLowerCase();
  if (low.indexOf('hiker://page/') === 0) {
    var name = u.substring('hiker://page/'.length);
    var q = name.indexOf('?');
    if (q >= 0) name = name.substring(0, q);
    var h = name.indexOf('#');
    if (h >= 0) name = name.substring(0, h);
    try { name = decodeURIComponent(name); } catch (e) {}
    var code = null;
    if (typeof __HK_PAGES === 'object' && __HK_PAGES) {
      if (__HK_PAGES[name] !== undefined) code = __HK_PAGES[name];
      else {
        var short = name.replace(/^\//, '');
        if (__HK_PAGES[short] !== undefined) code = __HK_PAGES[short];
      }
    }
    if (code === null) return '';
    var ruleText = String(code);
    if (ruleText.indexOf('js:') === 0) ruleText = ruleText.substring(3);
    return JSON.stringify({ name: name, path: name, rule: ruleText });
  }
  if (low.indexOf('hiker://files/') === 0 || low.indexOf('file://') === 0) {
    var content = __hkFileRead(u, 0);
    if (options && options.toHex) {
      var hex = '';
      for (var i = 0; i < content.length; i++) {
        var hc = content.charCodeAt(i).toString(16);
        hex += hc.length < 2 ? '0' + hc : hc;
      }
      return hex;
    }
    return content;
  }
  return '';
}
// 云盾标记守卫：原生 fetch 确认被 Cloudflare 挡住时，正文前加 \u0001CF
// 前缀回传（2026-12-06）。这里翻成中文错误抛出去，用户在站点页看到的是
// 「被盾挡住」而不是「暂无内容」——两者壳里能做的事完全不同。
function __hkGuardBlocked(out) {
  var text = typeof out === 'string' ? out : String(out == null ? '' : out);
  if (text.length > 2 && text.charCodeAt(0) === 1 && text.slice(1, 3) === 'CF') {
    throw new Error('这个站被 Cloudflare 盾挡住了（不是规则本身的问题），需要过盾中转才能取到内容');
  }
  return out;
}
fetch = function (url, options) {
  if (options && typeof options === 'object') return __hkGuardBlocked(__hkRequest(url, options));
  // 2026-12-06 修「鉴黄师这类站首页零条 / 播放页取不到」：无头
  // fetch(url) 原来直接走 __HK_NATIVE.fetch(url)，一个请求头都不带
  // —— 规则里写的 UA（__HK_UA）在这条路上丢了，站点按空 UA 或非浏览器
  // UA 直接回挑战页/403；而且原生那条 fetch 的过盾兜底只认无头请求，
  // 伪装通道在 Android 上又装不起来。统一改走 __hkRequest：合上规则 UA，
  // 走原生 requestJson 的「直连 → 过盾通道」完整升级链。
  return __hkGuardBlocked(__hkRequest(url, { headers: {} }));
};
fetchPC = fetch;
request = function (url, options) { return __hkGuardBlocked(__hkRequest(url, options || {})); };
get = function (url, headers) {
  return __hkGuardBlocked(__hkRequest(url, { method: 'GET', headers: headers || {} }));
};
post = function (url, body, options) {
  var headers = {};
  if (options && typeof options === 'object') {
    headers = options.headers || options;
  }
  return __hkGuardBlocked(__hkRequest(url, { method: 'POST', headers: headers, body: body }));
};
// sleep：同步忙等（运行页同口径，上限 10 秒；悦读 menu 页循环即调）。
// java.lang.Thread.sleep 见 java 对象字面量，同函数。
sleep = function (ms) {
  var end = Date.now() + Math.min(Math.max(Number(ms) || 0, 0), 10000);
  while (Date.now() < end) {}
};
// setTimeout/setInterval（桥接检查缺口 13）：QuickJS 核心无事件循环，
// 单次求值模型下无真定时器。口径：同步忙等（与 sleep 同帽 10 秒）后
// 立即执行回调；setInterval 同口径只执行一次（周期执行在单次求值
// 内无意义，记为已知差异，不静默丢回调）。
setTimeout = function (fn, ms) {
  sleep(ms);
  try {
    if (typeof fn === 'function') fn();
    else (0, eval)(String(fn));
  } catch (e) {}
  return 0;
};
setInterval = function (fn, ms) { return setTimeout(fn, ms); };
clearTimeout = function () {};
clearInterval = function () {};

// ---------- 变量存储 ----------
// putVar/getVar：口径（12.83「都要」）内存 + 落盘双份。进程内 varMap
// （`__HK_VARS`）是内存面，Dart 侧经信封回传后由 `HaikuoVarsStore`
// 按规则一份文件落盘；下次求值内存先从落盘载入（getVar 先读内存、
// 内存没有读落盘；重启后落盘值仍在）。
// putMyVar/getMyVar：官方是同一 varMap 里 `<标题>@<键>` 的另一把钥匙，
// 进程内有效、重启即失；咱们按票据隔离：每条规则（program）一把
// MY_TICKET，myVar 表由 Dart 侧按票据在进程内存里保管（`__HK_MY_VARS`），
// 随每次求值注入、随信封 `myVars` 字段回传，永不落盘。旧实现把 myVar
// 与 var 混在同一张表里（`putMyVar = putVar`），同名规则串仓、重启
// 幽灵复活，本批拆开：putVar 的键不再进 listMyVarKeys，clearMyVar
// 只清 myVar 表，不动 putVar 与 storage0。
if (typeof __HK_VARS !== 'object' || __HK_VARS === null) var __HK_VARS = {};
if (typeof __HK_MY_VARS !== 'object' || __HK_MY_VARS === null) var __HK_MY_VARS = {};
var __HK_ERROR = '';
getVar = function (key, fallback) {
  var k = String(key);
  if (Object.prototype.hasOwnProperty.call(__HK_VARS, k)) return __HK_VARS[k];
  return fallback === undefined ? '' : fallback;
};
putVar = function (key, value) {
  if (key !== null && typeof key === 'object') {
    if (typeof key.key === 'string') putVar(key.key, key.value);
    return;
  }
  __HK_VARS[String(key)] = value == null ? '' : String(value);
};
clearVar = function (key) {
  if (key === undefined || key === null || key === '') __HK_VARS = {};
  else delete __HK_VARS[String(key)];
};
getMyVar = function (key, fallback) {
  var k = String(key);
  if (Object.prototype.hasOwnProperty.call(__HK_MY_VARS, k)) return __HK_MY_VARS[k];
  return fallback === undefined ? '' : fallback;
};
putMyVar = function (key, value) {
  if (key !== null && typeof key === 'object') {
    if (typeof key.key === 'string') putMyVar(key.key, key.value);
    return;
  }
  __HK_MY_VARS[String(key)] = value == null ? '' : String(value);
};
clearMyVar = function (key) {
  if (key === undefined || key === null || key === '') {
    __HK_MY_VARS = {};
    return;
  }
  delete __HK_MY_VARS[String(key)];
};
listMyVarKeys = function () {
  var out = [];
  for (var k in __HK_MY_VARS) {
    if (!Object.prototype.hasOwnProperty.call(__HK_MY_VARS, k)) continue;
    out.push(k);
  }
  return out;
};
// setError（官方口径）：文案 = 标题 + '解析失败！'，行号用 MY_PRE_LINE
// 换算回用户规则真实行号（仅 sourceName 不含 eval 且差值为正时），
// 超 2000 字符截断。只记账不抛错：规则调完继续跑，脚本尾把
// `__HK_ERROR` 经信封回传，Dart 侧再按错误处理。
setError = function (e) {
  var title = (typeof MY_RULE !== 'undefined' && MY_RULE && MY_RULE.title) ? String(MY_RULE.title) : '';
  var raw = '';
  var line = 0;
  if (e != null && typeof e === 'object') {
    raw = String(e.message || e);
    if (typeof e.lineNumber === 'number') line = e.lineNumber;
    else if (typeof e.stack === 'string') {
      var sm = /:(\d+):\d+\)?\s*$/.exec(e.stack.split('\n')[0] || '');
      if (sm) line = parseInt(sm[1], 10) || 0;
      if (!line) {
        var lm = /line (\d+)/.exec(e.stack);
        if (lm) line = parseInt(lm[1], 10) || 0;
      }
    }
  } else raw = String(e == null ? '' : e);
  if (line > 0 && typeof MY_PRE_LINE === 'number' && MY_PRE_LINE > 0) {
    var real = line - MY_PRE_LINE - 1;
    if (real > 0) line = real;
  }
  var msg = title + '解析失败！' + (line > 0 ? '（第 ' + line + ' 行）' : '') + raw;
  if (msg.length > 2000) msg = msg.slice(0, 2000);
  __HK_ERROR = msg;
};
var storage0 = {};
try {
  var __hkStored0 = __HK_VARS['__hk_storage0__'];
  if (typeof __hkStored0 === 'string' && __hkStored0) storage0 = JSON.parse(__hkStored0) || {};
} catch (e) { storage0 = {}; }

// ---------- 杂项 ----------
// 纯函数补齐（指南 3.17/3.18，运行页已有、原生路缺）：
//   joinUrl        拼相对地址（10 条规则）
//   hexToBytes     16 进制串→字节数组（配 toHex 管线）
//   hexToBase64    16 进制串→base64（17 条）
//   toCorrectJSONString  纠正 JSON 串（4 条）
joinUrl = function (base, rel) {
  var b = String(base == null ? '' : base);
  var r = String(rel == null ? '' : rel);
  if (!r) return b;
  if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(r)) return r;
  if (r.indexOf('//') === 0) {
    var m = b.match(/^([a-zA-Z][a-zA-Z0-9+.-]*:)/);
    return (m ? m[1] : 'http:') + r;
  }
  if (r.charAt(0) === '/') {
    var o = b.match(/^([a-zA-Z][a-zA-Z0-9+.-]*:\/\/[^\/]+)/);
    return (o ? o[1] : '') + r;
  }
  var cut = b.indexOf('?');
  var head = cut >= 0 ? b.substring(0, cut) : b;
  var slash = head.lastIndexOf('/');
  if (slash < 0) return b + '/' + r;
  return head.substring(0, slash + 1) + r;
};
hexToBytes = function (hex) {
  var s = String(hex == null ? '' : hex).replace(/[^0-9a-fA-F]/g, '');
  var out = [];
  for (var i = 0; i + 1 < s.length; i += 2) out.push(parseInt(s.substr(i, 2), 16));
  return out;
};
hexToBase64 = function (hex) {
  var bytes = hexToBytes(hex);
  var bin = '';
  for (var i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  try { return btoa(bin); } catch (e) { return ''; }
};
toCorrectJSONString = function (text) {
  var s = String(text == null ? '' : text);
  try { JSON.parse(s); return s; } catch (e) {}
  // 常见病：单引号、裸键、尾逗号。按顺序修一轮再回（仍不合法就回原文）。
  var t = s
    .replace(/^\uFEFF/, '')
    .replace(/,\s*([}\]])/g, '$1')
    .replace(/([{\[])\s*'/g, '$1"')
    .replace(/'\s*([}\]])/g, '"$1')
    .replace(/'\s*:/g, '":')
    .replace(/:\s*'/g, ':"')
    .replace(/,\s*'/g, ',"')
    .replace(/'\s*,/g, '",')
    .replace(/([{,]\s*)([A-Za-z_$][A-Za-z0-9_$]*)\s*:/g, '$1"$2":');
  try { JSON.parse(t); return t; } catch (e) { return s; }
};
var __HK_TOASTS = [];
toast = function (text) { __HK_TOASTS.push(String(text == null ? '' : text)); };
copy = function () {};

// 批量取页（与一期运行时同语义）：tasks=[{url, options}]，
// 逐个同步取、失败给空串，结果按序回数组。壳内桥是同步请求，
// 顺序执行语义等价，只是没有并发加速——降级不报错。
batchFetch = function (tasks) {
  var out = [];
  var list = Array.isArray(tasks) ? tasks : [];
  for (var i = 0; i < list.length; i++) {
    var task = list[i] || {};
    try { out.push(fetch(task.url, task.options || task)); }
    catch (e) { out.push(''); }
  }
  return out;
};
bf = batchFetch;

// 批量执行（官方 batchExecute / 别名 be）：tasks=[{id, func, param}]，
// 顺序同步执行（壳内桥是同步的，顺序执行语义等价官方并发 + 逐条
// 回调；一期运行时同语义）。listener 有两种形态：函数
// (param, id, error, result)，或对象 {func, param}；每条完成
// 后调一次，回 'break' 提前停；successCount 达标后剩余任务不再
// 执行（官方的 successCount 是“成功几条就停”，不是总数）。
// 返回每条结果数组（一期运行时同口径；官方 Java 版回 void）。
batchExecute = function (tasks, listener, successCount) {
  var list = Array.isArray(tasks) ? tasks : [];
  var results = [];
  var successes = 0;
  var limit = (successCount === undefined || successCount === null)
      ? -1 : Number(successCount);
  if (isNaN(limit)) limit = -1;
  for (var i = 0; i < list.length; i++) {
    if (limit >= 0 && successes >= limit) break;
    var task = list[i] || {};
    var ret = null;
    var err = '';
    try {
      if (typeof task.func === 'function') ret = task.func(task.param);
      else if (typeof task.func === 'string' && task.func) {
        ret = (0, eval)('(' + task.func + ')')(task.param);
      } else ret = null;
      if (ret !== undefined) successes++;
    } catch (e) { err = String(e && e.message ? e.message : e); }
    results.push(ret);
    var stop = false;
    try {
      if (listener) {
        if (typeof listener === 'function') {
          var lr = listener(task.param, task.id, err, ret);
          if (lr === 'break') stop = true;
        } else if (typeof listener.func === 'function') {
          var lr2 = listener.func(listener.param, task.id, err, ret);
          if (lr2 === 'break') stop = true;
        }
      }
    } catch (e) {}
    if (stop) break;
  }
  return results;
};
be = batchExecute;
syncExecute = function (task) {
  var t = task || {};
  if (typeof t.func === 'function') return t.func(t.param);
  if (typeof t.func === 'string' && t.func) {
    return (0, eval)('(' + t.func + ')')(t.param);
  }
  return null;
};

// 全局哈希（海阔常见写法）：走 CryptoJS 工厂的纯 JS 实现。
md5 = function (text) {
  try { return CryptoJS.MD5(String(text == null ? '' : text)).toString(); }
  catch (e) { return ''; }
};
sha1 = function (text) {
  try { return CryptoJS.SHA1(String(text == null ? '' : text)).toString(); }
  catch (e) { return ''; }
};
sha256 = function (text) {
  try { return CryptoJS.SHA256(String(text == null ? '' : text)).toString(); }
  catch (e) { return ''; }
};
function __hkSerializeArg(arg) {
  if (typeof arg === 'function') return String(arg);
  if (arg === undefined) return 'undefined';
  try {
    var s = JSON.stringify(arg);
    return s === undefined ? JSON.stringify(String(arg)) : s;
  } catch (e) { return JSON.stringify(String(arg)); }
}
function __hkRegisterLazy(fn, args, base) {
  if (typeof fn !== 'function') return 'hiker://empty';
  var list = (args || []).slice();
  if (!list.length) list.push(base);
  else if (list[0] === undefined) list[0] = base;
  return String(base || '') + '@lazyRule=.js:(' + String(fn) + ')(' +
    list.map(__hkSerializeArg).join(',') + ')';
}
function __hkB64Encode(text) {
  var chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  var bytes = [];
  var s = String(text == null ? '' : text);
  for (var i = 0; i < s.length; i++) {
    var c = s.charCodeAt(i);
    if (c < 0x80) bytes.push(c);
    else if (c < 0x800) bytes.push(0xC0 | (c >> 6), 0x80 | (c & 63));
    else bytes.push(0xE0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
  }
  var out = '';
  for (var j = 0; j < bytes.length; j += 3) {
    var b0 = bytes[j], b1 = j + 1 < bytes.length ? bytes[j + 1] : 0, b2 = j + 2 < bytes.length ? bytes[j + 2] : 0;
    out += chars.charAt(b0 >> 2);
    out += chars.charAt(((b0 & 3) << 4) | (b1 >> 4));
    out += j + 1 < bytes.length ? chars.charAt(((b1 & 15) << 2) | (b2 >> 6)) : '=';
    out += j + 2 < bytes.length ? chars.charAt(b2 & 63) : '=';
  }
  return out;
}
function __hkB64Decode(text) {
  var chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  var clean = String(text == null ? '' : text).replace(/[^A-Za-z0-9+/=]/g, '');
  var bytes = [];
  for (var i = 0; i + 3 < clean.length + 1 && i < clean.length; i += 4) {
    var e0 = chars.indexOf(clean.charAt(i)), e1 = chars.indexOf(clean.charAt(i + 1));
    var e2 = clean.charAt(i + 2) === '=' ? 0 : chars.indexOf(clean.charAt(i + 2));
    var e3 = clean.charAt(i + 3) === '=' ? 0 : chars.indexOf(clean.charAt(i + 3));
    if (e0 < 0 || e1 < 0) break;
    bytes.push((e0 << 2) | (e1 >> 4));
    if (clean.charAt(i + 2) !== '=') bytes.push(((e1 & 15) << 4) | (e2 >> 2));
    if (clean.charAt(i + 3) !== '=') bytes.push(((e2 & 3) << 6) | e3);
  }
  var out = '';
  for (var j = 0; j < bytes.length; j++) {
    var b = bytes[j];
    if (b < 0x80) out += String.fromCharCode(b);
    else if (b >= 0xC0 && j + 1 < bytes.length) { out += String.fromCharCode(((b & 31) << 6) | (bytes[j + 1] & 63)); j++; }
    else if (b >= 0xE0 && j + 2 < bytes.length) { out += String.fromCharCode(((b & 15) << 12) | ((bytes[j + 1] & 63) << 6) | (bytes[j + 2] & 63)); j += 2; }
  }
  return out;
}

// ---------- btoa / atob（WebView 自带，QuickJS 壳里没有） ----------
// CryptoJS 工厂的 Base64.stringify 走 btoa、Base64.parse 走 atob。
// 这两个的语义是「二进制字符串 ⇄ base64」：每个字符码就是一个字节，
// 超过 0xFF 的截断，跟上面按 UTF-8 编的 $.base64Encode 不是一回事，
// 所以不能复用那对帮手，只能按字节单独实现。缺了它们，规则里所有
// 走 CryptoJS.enc.Base64 的签名/令牌一步都算不出来（壳里表现成
// 「规则执行失败」），而 WebView 时代这是浏览器白送的全局。
if (typeof window.btoa !== 'function') {
  window.btoa = function (input) {
    var chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    var s = String(input == null ? '' : input);
    var bytes = [];
    for (var i = 0; i < s.length; i++) bytes.push(s.charCodeAt(i) & 0xFF);
    var out = '';
    for (var j = 0; j < bytes.length; j += 3) {
      var b0 = bytes[j];
      var b1 = j + 1 < bytes.length ? bytes[j + 1] : 0;
      var b2 = j + 2 < bytes.length ? bytes[j + 2] : 0;
      out += chars.charAt(b0 >> 2);
      out += chars.charAt(((b0 & 3) << 4) | (b1 >> 4));
      out += j + 1 < bytes.length ? chars.charAt(((b1 & 15) << 2) | (b2 >> 6)) : '=';
      out += j + 2 < bytes.length ? chars.charAt(b2 & 63) : '=';
    }
    return out;
  };
}
if (typeof window.atob !== 'function') {
  window.atob = function (input) {
    var chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    var clean = String(input == null ? '' : input).replace(/[^A-Za-z0-9+/=]/g, '');
    var out = '';
    for (var i = 0; i < clean.length; i += 4) {
      var e0 = chars.indexOf(clean.charAt(i));
      var e1 = chars.indexOf(clean.charAt(i + 1));
      var e2 = clean.charAt(i + 2) === '=' ? 0 : chars.indexOf(clean.charAt(i + 2));
      var e3 = clean.charAt(i + 3) === '=' ? 0 : chars.indexOf(clean.charAt(i + 3));
      if (e0 < 0 || e1 < 0) break;
      out += String.fromCharCode((e0 << 2) | (e1 >> 4));
      if (clean.charAt(i + 2) !== '=') out += String.fromCharCode(((e1 & 15) << 4) | (e2 >> 2));
      if (clean.charAt(i + 3) !== '=') out += String.fromCharCode(((e2 & 3) << 6) | e3);
    }
    return out;
  };
}

// ---------- $ 工具箱（常用子集） ----------
var $ = function (selector, headers) {
  var base = typeof selector === 'string' ? selector : '';
  // .select(fn) 的选项来源（X5 桥与运行页同款）：首参是数组时取数组作选项，
  // 第二参数字是列数、第三参字符串是标题；非数组首参包成单选项。
  var selectOptions = null; var selectCol; var selectTitle;
  if (Array.isArray(selector)) {
    selectOptions = selector.map(function (v) { return String(v); });
    if (typeof headers === 'number') selectCol = headers;
    if (typeof arguments[2] === 'string') selectTitle = arguments[2];
  }
  var chain = Object.create($);
  chain.rule = function (fn) { return base + '@rule=.js:(' + String(fn) + ')()'; };
  chain.lazyRule = function (fn) {
    return __hkRegisterLazy(fn, Array.prototype.slice.call(arguments, 1), base);
  };
  chain.image = function (fn) {
    var args = [];
    for (var i = 1; i < arguments.length; i++) args.push(__hkSerializeArg(arguments[i]));
    if (!args.length) args.push('input');
    return base + '@headers=' + JSON.stringify(headers || {}) + '@js=(' + String(fn) + ')(' + args.join(',') + ')';
  };
  chain.x5Rule = function (fn) { return 'javascript:(' + String(fn) + ')()'; };
  // .input(fn)：回 input://{value, js} 串（壳点选时弹输入框，回调
  // 以用户输入为 input 求值；一期 chained.input 同口径，阅漫君/
  // 听合集 find_rule 首屏即用它拼搜索框入口）。
  chain.input = function (fn) {
    return 'input://' + JSON.stringify({ value: base, js: '(' + String(fn) + ')(input)' });
  };
  // .confirm(fn)：回 confirm://<base>.js:(fn)() 串（一期同口径）。
  chain.confirm = function (fn) {
    return 'confirm://' + base + '.js:(' + String(fn) + ')()';
  };
  // .select(fn)：弹选项列表（官方 ev 口径；X5 桥与运行页同款实现，某聚合即用）。
  // 回 select://{options, js, title?, col?} 串，壳点选时弹对话框，选中后
  // 以选中文本为 input 求值回调（回调形参名不用，读 input，与规则写法一致）。
  chain.select = function (fn) {
    var args = [];
    for (var i = 1; i < arguments.length; i++) args.push(__hkSerializeArg(arguments[i]));
    var cfg = { options: selectOptions ? selectOptions.slice() : [base], js: '(' + String(fn) + ')(' + args.join(',') + ')' };
    if (selectTitle !== undefined) cfg.title = selectTitle;
    if (typeof selectCol === 'number') cfg.col = selectCol;
    return 'select://' + JSON.stringify(cfg);
  };
  // .b64()：链式恒等（一期窄口径：唯一用例不依赖线上编码格式）。
  chain.b64 = function () { return chain; };
  return chain;
};
$.lazyRule = function (fn) {
  return __hkRegisterLazy(fn, Array.prototype.slice.call(arguments, 1), '');
};
$.toString = function (fn) {
  if (typeof fn !== 'function') return String(fn);
  var args = [];
  for (var i = 1; i < arguments.length; i++) args.push(__hkSerializeArg(arguments[i]));
  return '(' + String(fn) + ')(' + args.join(',') + ')';
};
$.parse = function (text) { return JSON.parse(text); };
$.stringify = function (value) { return JSON.stringify(value); };
$.base64Encode = __hkB64Encode;
$.base64Decode = __hkB64Decode;
$.random = function (n) { return Math.floor(Math.random() * (n || 1000)); };
$.log = function () { try { log.apply(null, arguments); } catch (e) {} return arguments[0]; };
$.type = function (value) {
  if (value === null) return 'null';
  if (value === undefined) return 'undefined';
  var tag = Object.prototype.toString.call(value);
  var m = /^\[object (\w+)\]$/.exec(tag);
  return m ? m[1].toLowerCase() : typeof value;
};
$.exports = {};
$.importParam = '';
// require：先查规则自带的 pages 子页（三期零回落：子页框架型的引擎/
// UI 库都在 pages 里，如瓜子影视的 gz/uir；二期把 path 当 URL 拉必然
// 失败、整站被挡）。官方 G11 口径：
//   c 须为 http(s)、hiker://files/、hiker://page/<标题>、
//     hiker://assets/ 或 file://，在调用方作用域求值并返回结果；
//   hiker://page/<标题> 剥查询串（?rule=标题 这类调用方后缀不进
//     键名，如青豆 preRule 的 defaultConfigs 调用）；
//   hiker://files/ 与 file:// 读当次文件仓里的同名脚本再求值；
//   hiker://assets/ 只认官方白名单六项，壳内无这批文本，回 {}；
//   options 原样透传作 fetch 选项（v 缓存版本号壳内无持久缓存，
//     忽略）；失败抛「获取远程依赖失败」或「require地址必须为
//     http地址」。
// 例外：裸名（uixs/xsb 这类 UI 库）先查本地子页——杏色吧型规则与
// 现有 fixture 全是裸名写法，官方「相对路径抛异常」不对裸名动刀；
// 裸名本地没有时沿旧口径远程拉一次（不断老规则的 silent 退路）。
// relyfile：远程依赖约定变量（聚影√/聚阅√ 的 preRule 模板）：
// 官方 require 在调用方作用域求值，远端 require.js 往调用方作用域
// 写 relyfile（本次加载到的依赖地址）；规则随后 `if (relyfile)`
// 判断是否拿到依赖、再 `initConfig({依赖: relyfile})`。
// 远端取不到时它从未被赋值，规则读它会抛 `relyfile is not defined`
// （第四轮聚影√/聚阅√ 即卡在这里）。壳内先给它一个初值 ''：
// 拿不到依赖时读到 '' 即干净失败（initConfig 拿到空依赖，
// find_rule 的 require('') 回 {}，不炸、不抛未定义错）；远端脚本
// 随后给它赋值照常生效。
// 不用 `var`：var 会建成不可配置属性，子页 `let relyfile` 重声明
// 会报 SyntaxError；裸赋值只建可配置属性，let 重声明不受影响。
relyfile = '';
$.require = function (path, options, v) {
  var p = String(path || '');
  function __hkRequireLocal(name) {
    if (typeof __HK_PAGES !== 'object' || !__HK_PAGES) return null;
    var key = String(name || '');
    var q = key.indexOf('?');
    if (q >= 0) key = key.substring(0, q);
    var h = key.indexOf('#');
    if (h >= 0) key = key.substring(0, h);
    try { key = decodeURIComponent(key); } catch (e) {}
    if (__HK_PAGES[key] !== undefined) return __HK_PAGES[key];
    var short = key.replace(/^hiker:\/\/page\//, '').replace(/^\//, '');
    if (__HK_PAGES[short] !== undefined) return __HK_PAGES[short];
    return null;
  }
  function __hkRequireEval(code) {
    var prev = $.exports;
    $.exports = {};
    try { (0, eval)(String(code || '')); } finally { var out = $.exports; $.exports = prev; }
    return out;
  }
  if (/^hiker:\/\/page\//i.test(p)) {
    var local = __hkRequireLocal(p);
    if (local === null) return {};
    var code = String(local);
    if (code.indexOf('js:') === 0) code = code.substring(3);
    return __hkRequireEval(code);
  }
  if (/^hiker:\/\/files\//i.test(p) || /^file:\/\//i.test(p)) {
    return __hkRequireEval(__hkFileRead(p, 0));
  }
  if (/^hiker:\/\/assets\//i.test(p)) return {};
  if (/^https?:\/\//i.test(p)) {
    var remote = fetch(p, options || {});
    if (!remote) throw new Error('获取远程依赖失败：' + p);
    return __hkRequireEval(remote);
  }
  if (/^[a-z][a-z0-9+.-]*:/i.test(p) || p.indexOf('/') === 0 ||
      p.indexOf('./') === 0 || p.indexOf('../') === 0) {
    throw new Error('require地址必须为http地址：' + p);
  }
  var bare = __hkRequireLocal(p);
  if (bare !== null) {
    var bareCode = String(bare);
    if (bareCode.indexOf('js:') === 0) bareCode = bareCode.substring(3);
    return __hkRequireEval(bareCode);
  }
  var remoteBare = fetch(p, options || {});
  return __hkRequireEval(remoteBare);
};
// 全局 require：规则 find_rule/searchFind 首行直接调 require(...)，
// 与 $.require 同一实现（官方 G11）。
require = $.require;

// ---------- 宿主杂项（三期补面） ----------
// getParam：从 MY_URL 的查询串取参数（pages 小程序与详情代码常用）。
function getParam(key, fallback) {
  try {
    var url = String(typeof MY_URL !== 'undefined' ? MY_URL : '');
    var q = url.indexOf('?');
    if (q >= 0) {
      var pairs = url.substring(q + 1).split('&');
      for (var i = 0; i < pairs.length; i++) {
        var eq = pairs[i].indexOf('=');
        var k = eq >= 0 ? pairs[i].substring(0, eq) : pairs[i];
        if (decodeURIComponent(k) === String(key)) {
          return eq >= 0
              ? decodeURIComponent(pairs[i].substring(eq + 1))
              : '';
        }
      }
    }
  } catch (e) {}
  return fallback === undefined ? '' : fallback;
}
// setItem/getItem：规则级持久键值，走 vars 仓落盘（'__hk_item__' 前缀
// 与规则 putVar 的键空间隔开，避免互相踩）。
// 官方上限（桥接检查缺口 11 尾）：单值/键 >512KB 或整份 >1MB 抛错。
function __hkStoreSize(prefix) {
  var n = 0;
  for (var k in __HK_VARS) {
    if (k.indexOf(prefix) === 0) n += String(__HK_VARS[k]).length;
  }
  return n;
}
function setItem(key, value) {
  var k = String(key);
  var v = value == null ? '' : String(value);
  if (k.length > 512 * 1024 || v.length > 512 * 1024) throw new Error('setItem 超过 512KB 上限');
  var old = __HK_VARS['__hk_item__' + k];
  var total = __hkStoreSize('__hk_item__') - (old ? String(old).length : 0) + v.length;
  if (total > 1024 * 1024) throw new Error('setItem 整份超过 1MB 上限');
  __HK_VARS['__hk_item__' + k] = v;
}
function getItem(key, fallback) {
  var k = '__hk_item__' + String(key);
  if (Object.prototype.hasOwnProperty.call(__HK_VARS, k)) {
    return __HK_VARS[k];
  }
  return fallback === undefined ? '' : fallback;
}
function clearItem(key) {
  if (key === undefined || key === null || key === '') {
    for (var k in __HK_VARS) {
      if (k.indexOf('__hk_item__') === 0) delete __HK_VARS[k];
    }
  } else {
    delete __HK_VARS['__hk_item__' + String(key)];
  }
}
// getPublicItem/setPublicItem：公共存储（运行页同款；客户端侧与
// setItem 同仓不同前缀，同一 512KB/1MB 上限口径）。
function setPublicItem(key, value) {
  var k = String(key);
  var v = value == null ? '' : String(value);
  if (k.length > 512 * 1024 || v.length > 512 * 1024) throw new Error('setPublicItem 超过 512KB 上限');
  var old = __HK_VARS['__hk_public__' + k];
  var total = __hkStoreSize('__hk_public__') - (old ? String(old).length : 0) + v.length;
  if (total > 1024 * 1024) throw new Error('setPublicItem 整份超过 1MB 上限');
  __HK_VARS['__hk_public__' + k] = v;
}
function getPublicItem(key, fallback) {
  var k = '__hk_public__' + String(key);
  if (Object.prototype.hasOwnProperty.call(__HK_VARS, k)) {
    return __HK_VARS[k];
  }
  return fallback === undefined ? '' : fallback;
}
// getRule / getUrl：官方口径——getRule 回 MY_RULE 的 JSON 串
// （总仓库 find_rule 首行即 JSON.parse(getRule())），getUrl 原样
// 回注入的 MY_URL。调用时求值，垫片在 MY_* 注入前定义也无妨。
getRule = function () { return JSON.stringify(MY_RULE); };
getUrl = function () { return MY_URL; };
// getUaObject：回 {mobileUa, pcUa} 的 JSON 串（官方 G08）；两个 UA
// 由驱动按规则 ua 关键字（pc/mobile/完整串）解析后注入
// __HK_MOBILE_UA / __HK_PC_UA（缺省取官方 constants 原文）。
getUaObject = function () {
  return JSON.stringify({
    mobileUa: (typeof __HK_MOBILE_UA !== 'undefined' && __HK_MOBILE_UA) || '',
    pcUa: (typeof __HK_PC_UA !== 'undefined' && __HK_PC_UA) || ''
  });
};
// initConfig：规则 preRule 用它把远程依赖索引写进全局 config
// （一期运行时同名函数；三期垫片此前缺失，聚影√/聚阅√ 首行即用）。
initConfig = function (obj) {
  config = obj || {};
  try { window.config = config; } catch (e) {}
};

// ---------- 文件 API（三期补面，官方 G07 口径） ----------
// 壳内没有真实文件系统：文件存在当次求值的 __HK_FILES 仓里，经
// __HK_VARS['__hk_files__'] 随变量信封持久化（同一规则客户端实例
// 内跨次调用可见；清变量/删规则即丢，与官方「规则目录」同生命
// 周期，跨设备同步不在本批范围）。
// 键归一：hiker://files/X、file://X 剥前缀留 X；纯文件名原样留名；
// 带分隔符的相对路径原样留路径（不拼规则标题，避免同名串文件）。
var __HK_FILES = {};
try {
  var __hkFilesRaw = (typeof __HK_VARS === 'object' && __HK_VARS)
      ? __HK_VARS['__hk_files__'] : '';
  if (typeof __hkFilesRaw === 'string' && __hkFilesRaw) {
    var __hkFilesParsed = JSON.parse(__hkFilesRaw);
    if (__hkFilesParsed && typeof __hkFilesParsed === 'object') __HK_FILES = __hkFilesParsed;
  }
} catch (e) { __HK_FILES = {}; }
function __hkFileNorm(p) {
  var s = String(p || '');
  s = s.replace(/^hiker:\/\/files\//i, '').replace(/^file:\/\//i, '');
  var q = s.indexOf('?');
  if (q >= 0) s = s.substring(0, q);
  var h = s.indexOf('#');
  if (h >= 0) s = s.substring(0, h);
  while (s.charAt(0) === '/') s = s.substring(1);
  return s;
}
function __hkFileBlocked(p) {
  var norm = __hkFileNorm(p).toLowerCase();
  if (norm.indexOf('/backup/') >= 0 || norm.indexOf('backup/') === 0) return true;
  var base = norm.split('/').pop();
  var dot = base.lastIndexOf('.');
  if (dot >= 0) {
    var ext = base.substring(dot);
    if (ext === '.zip' || ext === '.db' || ext === '.apk' ||
        ext === '.mp4' || ext === '.png' || ext === '.jpg') return true;
  }
  return false;
}
// 文件加解密密钥：存规则 storage 的 'i--' 键，首次自动生成时间戳
// 密钥（官方 saveFile 口径）；清变量后密钥丢了，旧密文读回 ''。
function __hkFileKey() {
  var k = __HK_VARS['i--'];
  if (typeof k === 'string' && k) return k;
  k = 'hk' + Date.now() + Math.floor(Math.random() * 1000000000);
  __HK_VARS['i--'] = k;
  return k;
}
function __hkFileRead(name, mode) {
  try {
    var key = __hkFileNorm(name);
    if (!key || __hkFileBlocked(name)) return '';
    var entry = __HK_FILES[key];
    if (entry === undefined || entry === null) return '';
    var data = (typeof entry === 'string') ? entry : String(entry.data || '');
    var enc = (typeof entry === 'object' && entry.enc === 1);
    if (enc && Number(mode) === 1) {
      try {
        var plain = CryptoJS.AES.decrypt(data, __hkFileKey()).toString(CryptoJS.enc.Utf8);
        return plain || '';
      } catch (e) { return ''; }
    }
    return data;
  } catch (e) { return ''; }
}
// readFile(filePath, mode=1)：含分隔符明文读；纯文件名读规则目录
// 同名文件，mode==1 时 AES 解密；不存在/黑名单/解密失败回 ''。
readFile = function (name, mode) {
  return __hkFileRead(name, mode === undefined ? 1 : mode);
};
// writeFile(filePath, content)：明文覆盖写；黑名单扩展名与 /backup/
// 路径静默拦截（回 false，不抛错）。
writeFile = function (name, content, mode) {
  try {
    var key = __hkFileNorm(name);
    if (!key || __hkFileBlocked(name)) return false;
    __HK_FILES[key] = { enc: 0, data: String(content == null ? '' : content) };
    return true;
  } catch (e) { return false; }
};
// saveFile(filePath, content, mode=1)：hiker://files/ 前缀或含分隔符
// 明文直写；纯文件名写规则目录，mode==1 时 AES 加密；黑名单先于
// 全部分支统一判断、静默拦截。
saveFile = function (name, content, mode) {
  try {
    var key = __hkFileNorm(name);
    if (!key || __hkFileBlocked(name)) return false;
    var m = (mode === undefined ? 1 : Number(mode));
    var raw = String(content == null ? '' : content);
    var plainPath = /^hiker:\/\/files\//i.test(String(name || '')) ||
        /^file:\/\//i.test(String(name || '')) ||
        key.indexOf('/') >= 0;
    if (m === 1 && !plainPath) {
      var cipher = '';
      try { cipher = CryptoJS.AES.encrypt(raw, __hkFileKey()).toString(); } catch (e) { return false; }
      __HK_FILES[key] = { enc: 1, data: cipher };
    } else {
      __HK_FILES[key] = { enc: 0, data: raw };
    }
    return true;
  } catch (e) { return false; }
};
// getPath：hiker://files/x → 'file://x'；file://x 原样；其它原样拼
// file://；不检查存在（官方 G07；壳内无真实根目录，file:// 后的
// 路径即文件仓键，播放侧按本地文件取用时再映射）。
getPath = function (path) {
  try {
    var p = String(path || '');
    if (/^hiker:\/\/files\//i.test(p)) return 'file://' + p.substring('hiker://files/'.length);
    if (/^file:\/\//i.test(p)) return p;
    return 'file://' + p;
  } catch (e) { return ''; }
};
// downloadFile/saveImage/writeHexFile（桥接检查缺口 8）：运行页走
// native 下载/存图；客户端无下载通道，口径是取回写进文件仓
// （与 saveFile 同仓，规则后继 readFile 可读；真落盘是壳内下载
// 体系的事，不在这里伪造路径）。
downloadFile = function (url, dest, headers) {
  try {
    var t = fetch(url, headers ? { headers: headers } : {});
    if (t) writeFile(dest, t);
  } catch (e) {}
  return String(dest || '');
};
saveImage = function (urls, dest) {
  try {
    var list = Array.isArray(urls) ? urls : [urls];
    if (list.length) downloadFile(list[0], dest);
  } catch (e) {}
  return true;
};
writeHexFile = function (path, hex) {
  try {
    var s = String(hex || '').replace(/\s+/g, '');
    var out = '';
    for (var i = 0; i + 1 < s.length; i += 2) {
      out += String.fromCharCode(parseInt(s.substring(i, i + 2), 16));
    }
    return writeFile(path, out);
  } catch (e) { return false; }
};
fileExist = function (path) {
  try {
    var key = __hkFileNorm(path);
    if (!key || __hkFileBlocked(path)) return false;
    return __HK_FILES[key] !== undefined;
  } catch (e) { return false; }
};
deleteFile = function (name) {
  try {
    var key = __hkFileNorm(name);
    if (!key) return false;
    var had = __HK_FILES[key] !== undefined;
    delete __HK_FILES[key];
    return had;
  } catch (e) { return false; }
};
function getIP() { return ''; }
// log / print：原生桥自带（huoyi_quickjs.c 全局挂 noop），垫片只在
// 桥没给时兜底（聚影√ preRule 的 catch 里直接调 log(e.message)，
// 桥外运行器或其它桥缺了它整支脚本就炸）。
if (typeof log === 'undefined') { log = function () {}; }
if (typeof print === 'undefined') { print = function () {}; }
// parseDom 系（一期运行时同名函数；原生桥只给 pdfa/pdfh/pd，规则
// 直接调 parseDomForArray/parseDomForHtml 时三期垫片此前缺失，
// 第一小说首行即用）：
//   parseDomForHtml(html, rule) = pdfh(html, rule)
//   parseDomForArray(html, rule) = pdfa(html, rule)——原生 pdfa 回
//     的是 JSON 数组串，规则拿它当数组下标取，先解析成数组再回；
//   parseDom(html, rule, baseUrl) = pd(html, rule, baseUrl)。
// getPastes：官方 G08 口径——回可用云剪贴板名称数组（编译期常量
// 6 项：云剪贴板2/5/6/7/9/10，无连通性探测）。三期无云剪贴板桥，
// 只回官方常量名数组（青豆 utils 的 encTypeList 拼接即用它；
// sharePaste/parsePaste 需真实上传/解析链路，不在本批范围）。
// confirm：官方宿主弹窗（字符串形态回布尔；对象形态按选择执行
// confirm/cancel 里的代码串）。三期求值无人交互：恒回 false（等
// 同用户点了取消），不执行 confirm/cancel 代码串；青豆 main 的
// 两次调用 confirm/cancel 均为空串，返回值不影响流程。
// addListener：页面生命周期监听注册（一期 registerPageListener；
// 只认 onClose/onRefresh，回调在页关闭/刷新时跑）。三期单次求值
// 无页面生命周期：记下不执行（与「页没关、没刷新」同一结果）。
// $.addListener 与全局共用同一份口径。
addListener = function (event, code) {};
$.addListener = addListener;
// setPageTitle/getPageTitle：官方 G08 口径——广播标题事件，同脚本
// 内 getPageTitle 立即可见。三期单次求值无页面：只记值不广播
// （第一小说 find_rule 首行即调 setPageTitle）。
var __HK_PAGE_TITLE = '';
// base64Encode/base64Decode：一期运行时同名函数（UTF-8 编解码；
// 与 $.base64Encode/Decode 同口径，阅漫君/听合集 find_rule 即用）。
base64Encode = function (text) { try { return btoa(unescape(encodeURIComponent(String(text == null ? '' : text)))); } catch (e) { return ''; } };
base64Decode = function (text) { try { return decodeURIComponent(escape(atob(String(text == null ? '' : text)))); } catch (e) { return ''; } };
setPageTitle = function (title) { __HK_PAGE_TITLE = String(title == null ? '' : title); };
getPageTitle = function () { return __HK_PAGE_TITLE; };
confirm = function (arg) { return false; };
getPastes = function () {
  return ['云剪贴板2', '云剪贴板5', '云剪贴板6', '云剪贴板7', '云剪贴板9', '云剪贴板10'];
};
parseDom = function (html, rule, baseUrl) {
  try {
    var v = pd(html, rule, baseUrl);
    return v == null ? '' : String(v);
  } catch (e) { return ''; }
};
parseDomForHtml = function (html, rule) {
  try {
    var v = pdfh(html, rule);
    return v == null ? '' : String(v);
  } catch (e) { return ''; }
};
parseDomForArray = function (html, rule) {
  try {
    var raw = pdfa(html, rule);
    if (typeof raw === 'string') {
      try {
        var parsed = JSON.parse(raw || '[]');
        return parsed instanceof Array ? parsed : [];
      } catch (e) { return []; }
    }
    return raw instanceof Array ? raw : [];
  } catch (e) { return []; }
};

// ---------- 选择器链声明式求值（三期） ----------
// 语义对位一期运行时的 evalDeclarative：`list;name&&chain...` 分段、
// 字段命名/位置映射、`.js:` 后处理；取值走原生 pdfa/pd 桥（CatVod
// 约定：pdfa 回元素外层 HTML 的 JSON 数组串，pd 按链尾取文本/属性）。
var __HK_HTML_TAGS = {
  a: 1, div: 1, span: 1, li: 1, ul: 1, ol: 1, img: 1, p: 1, h1: 1, h2: 1,
  h3: 1, h4: 1, h5: 1, h6: 1, body: 1, html: 1, section: 1, article: 1,
  dl: 1, dt: 1, dd: 1, table: 1, tr: 1, td: 1, th: 1, form: 1, input: 1,
  button: 1, i: 1, b: 1, em: 1, strong: 1, small: 1, figure: 1,
  figcaption: 1, header: 1, footer: 1, nav: 1, main: 1, video: 1,
  source: 1, script: 1, style: 1, title: 1, meta: 1, link: 1
};
function __hkChainTail(chain) {
  var parts = String(chain || '').split('&&')
      .map(function (x) { return x.trim(); })
      .filter(function (x) { return x !== ''; });
  if (parts.length > 1) {
    var last = parts[parts.length - 1];
    if (last === 'Text' || last === 'Html' || last === 'OuterHtml') {
      return last;
    }
    if (/^[A-Za-z_][\w:.-]*$/.test(last) && !__HK_HTML_TAGS[last.toLowerCase()]) {
      return last;
    }
  }
  return '';
}
function __hkNativePdfa(html, chain) {
  try {
    var raw = pdfa(html, chain);
    if (typeof raw === 'string') {
      var parsed = JSON.parse(raw || '[]');
      return parsed instanceof Array ? parsed : [];
    }
    return raw instanceof Array ? raw : [];
  } catch (e) { return []; }
}
function __hkNativePd(html, chain) {
  try {
    var v = pd(html, chain);
    return v == null ? '' : String(v);
  } catch (e) { return ''; }
}
function __hkResolveUrl(base, ref) {
  ref = String(ref || '').trim();
  if (!ref) return ref;
  if (/^[a-z][a-z0-9+.-]*:/i.test(ref) || ref.indexOf('//') === 0) return ref;
  var m = /^([a-z][a-z0-9+.-]*:\/\/[^/?#]+)([^?#]*)/i.exec(String(base || ''));
  if (!m) return ref;
  var origin = m[1];
  var path = m[2] || '/';
  if (ref.charAt(0) === '/') return origin + ref;
  if (ref.charAt(0) === '?' || ref.charAt(0) === '#') return origin + path + ref;
  var dir = path.substring(0, path.lastIndexOf('/') + 1);
  var segs = (dir + ref).split('/');
  var out = [];
  for (var i = 0; i < segs.length; i++) {
    if (segs[i] === '.') continue;
    if (segs[i] === '..') { out.pop(); continue; }
    out.push(segs[i]);
  }
  return origin + out.join('/');
}
// 返回字段对象数组；detailMode 时带 url 的条目补 text_2 集型，
// 让壳详情映射把它们认作选集（声明式详情链的标准形态就是集列表）。
// 字段名白名单与位置表与一期运行时 evalDeclarative 逐字对位
// （DECL_FIELD_NAMES / DECL_POSITIONAL）：段首在白名单里才算
// 命名字段并从链里摘掉，否则整段是选择器链、名按段序取。
var __HK_DECL_FIELDS = {
  title: 'title', pic: 'pic', pic_url: 'pic', img: 'pic',
  cover: 'pic', desc: 'desc', remarks: 'desc', note: 'desc',
  url: 'url', link: 'url', content: 'content',
  col_type: 'col_type', coltype: 'col_type'
};
var __HK_DECL_POSITIONAL = ['', 'title', 'pic', 'desc', 'url', 'content', 'col_type'];
function __hkEvalDeclarative(html, ruleText, detailMode) {
  var text = String(ruleText || '').trim();
  if (!text || text === '*') return [];
  var segments = text.split(';');
  var listChain = segments[0].trim();
  var nodes = (listChain === '' || listChain === '*')
    ? [html]
    : (__hkNativePdfa(html, listChain) || []);
  if (segments.length === 1) {
    // 只有一条链：整页取值算一个条目（一期运行时同语义）。
    var single = nodes.length ? __hkNativePd(html, listChain) : '';
    return single
      ? [{ title: single, url: MY_URL, col_type: 'text_1' }]
      : [];
  }
  var fields = [];
  for (var s = 1; s < segments.length; s++) {
    var seg = segments[s].trim();
    if (!seg) continue;
    var jsAt = seg.indexOf('.js:');
    var transform = '';
    var chainPart = seg;
    if (jsAt >= 0) {
      transform = seg.substring(jsAt + 4);
      chainPart = seg.substring(0, jsAt);
    }
    var segParts = chainPart.split('&&')
        .map(function (x) { return x.trim(); })
        .filter(function (x) { return x !== ''; });
    if (!segParts.length) continue;
    var name = '';
    if (segParts.length > 1) {
      var mapped = __HK_DECL_FIELDS[segParts[0].toLowerCase()];
      if (mapped) {
        name = mapped;
        segParts = segParts.slice(1);
      }
    }
    if (!name) name = __HK_DECL_POSITIONAL[s] || '';
    if (!name) continue;
    fields.push({ name: name, chain: segParts.join('&&'), js: transform, raw: seg });
  }
  var items = [];
  for (var n = 0; n < nodes.length; n++) {
    var node = String(nodes[n]);
    var item = {};
    var anyValue = false;
    for (var f = 0; f < fields.length; f++) {
      var field = fields[f];
      var value = __hkNativePd(node, field.chain);
      value = value == null ? '' : String(value);
      if (field.js) {
        try {
          value = String((0, eval)(
              '(function(input){ ' + field.js + ' })')(value) || '');
        } catch (e) { value = ''; }
      }
      if (value) anyValue = true;
      if (field.name === 'pic') {
        item.pic_url = __hkResolveUrl(MY_URL, value);
        item.pic = item.pic_url;
      } else if (field.name === 'url') {
        item.url = field.raw === '*' ? MY_URL : __hkResolveUrl(MY_URL, value);
      } else {
        item[field.name] = value;
      }
    }
    if (detailMode && item.url && !item.col_type) item.col_type = 'text_2';
    if (anyValue || item.title || item.url) items.push(item);
  }
  return items;
}
function __hkRunDeclarative(ruleText, mode) {
  var html = '';
  try { html = String(fetch(MY_URL) || ''); } catch (e) { html = ''; }
  setResult(__hkEvalDeclarative(html, ruleText, mode === 'detail'));
}

// ---------- link 型通用提取（三期） ----------
// link 型规则只有一个网址：m3u 播放列表按频道出卡，普通网页按带图
// 锚点出卡；详情在页内找媒体直链，找不到由壳客户端出中文降级说明。
function __hkRunLinkPage(url) {
  var text = '';
  try { text = String(fetch(url) || ''); } catch (e) { text = ''; }
  var items = [];
  if (/^\s*#EXTM3U/.test(text)) {
    var lines = text.split(/\r?\n/);
    var pending = '';
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i].trim();
      if (line.indexOf('#EXTINF:') === 0) {
        var comma = line.lastIndexOf(',');
        pending = comma >= 0 ? line.substring(comma + 1).trim() : '';
      } else if (/^https?:\/\//i.test(line)) {
        items.push({
          title: pending || '频道', url: line, col_type: 'movie_1'
        });
        pending = '';
      }
    }
    setResult(items);
    return;
  }
  var anchors = __hkNativePdfa(text, 'a');
  var seen = {};
  for (var a = 0; a < anchors.length; a++) {
    var frag = String(anchors[a]);
    var hm = /href\s*=\s*"([^"]+)"/i.exec(frag) ||
        /href\s*=\s*'([^']+)'/i.exec(frag);
    if (!hm) continue;
    var href = hm[1].trim();
    if (!href || href.charAt(0) === '#' ||
        /^javascript:/i.test(href)) continue;
    var abs = __hkResolveUrl(url, href);
    if (seen[abs]) continue;
    seen[abs] = 1;
    var im = /<img[^>]*\ssrc\s*=\s*"([^"]+)"/i.exec(frag) ||
        /<img[^>]*\ssrc\s*=\s*'([^']+)'/i.exec(frag);
    var pic = im ? __hkResolveUrl(url, im[1]) : '';
    var title = frag.replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' ').trim();
    if (!pic && !title) continue;
    items.push({
      title: title || '条目', pic: pic, url: abs, col_type: 'movie_3'
    });
  }
  setResult(items);
}
function __hkRunLinkDetail(url) {
  var text = '';
  try { text = String(fetch(url) || ''); } catch (e) { text = ''; }
  var found = [];
  var seen = {};
  var re = /https?:\/\/[^\s"'<>]+\.(?:m3u8|mp4)(?:\?[^\s"'<>]*)?/gi;
  var m;
  while ((m = re.exec(text)) !== null) {
    if (seen[m[0]]) continue;
    seen[m[0]] = 1;
    found.push({
      title: found.length ? '线路' + (found.length + 1) : '正片',
      url: m[0],
      col_type: 'text_2'
    });
  }
  setResult(found);
}
// 播放页取真地址（2026-12-06 增强，原口径只认 player_aaaa 与裸直链，
// 一批站因此「有分类有列表但点开播不了」）：
//   1. MacCMS 的 player_aaaa（encrypt 0 明文 / 1 地址编码 / 2 base64），
//      相对地址按播放页 URL 补全；
//   2. 内联播放器变量：url / file / source / video / videoUrl / m3u8 等
//      字段，值像媒体地址才收；
//   3. 页内媒体直链扫描（含 https:\/\/ 转义形态）；
//   4. 以上都没有时，进一层 iframe（播放页套播放页），在 iframe 页里
//      按 1—3 再找一次。
// 找到的地址回 setResult 一条，壳客户端再走一轮取址判定（直链/lazy/
// JSON 都认）。
function __hkPlayUrlFromHtml(html, base) {
  var text = String(html || '');
  if (!text) return '';
  var found = '';
  var at = text.indexOf('player_aaaa');
  if (at >= 0) {
    var open = text.indexOf('{', at);
    if (open >= 0) {
      var depth = 0;
      var end = -1;
      for (var i = open; i < text.length; i++) {
        var ch = text.charAt(i);
        if (ch === '{') depth++;
        else if (ch === '}') {
          depth--;
          if (depth === 0) { end = i; break; }
        }
      }
      if (end > open) {
        try {
          var cfg = JSON.parse(text.substring(open, end + 1));
          var u = String(cfg.url || '');
          if (u) {
            if (cfg.encrypt === 1 || cfg.encrypt === '1') {
              try { u = decodeURIComponent(u); } catch (e) {}
            } else if (cfg.encrypt === 2 || cfg.encrypt === '2') {
              u = __hkB64Decode(u);
            }
            found = __hkResolveUrl(base, u);
          }
        } catch (e) {}
      }
    }
  }
  if (!found) {
    var re = /["']?(?:url|file|src|source|video|videoUrl|video_url|m3u8|mp4|playUrl|play_url)["']?\s*[:=]\s*["']([^"']{8,})["']/gi;
    var mm;
    while ((mm = re.exec(text)) !== null) {
      var cand = String(mm[1] || '').trim();
      if (!cand) continue;
      if (/\.(?:m3u8|mp4|mkv|flv|ts)(?:\?|#|$)/i.test(cand) ||
          /\/(?:index\.m3u8|playlist\.m3u8|hls\/)/i.test(cand)) {
        found = __hkResolveUrl(base, cand);
        break;
      }
    }
  }
  if (!found) {
    var m = /https?:\/\/[^\s"'<>\\]+\.(?:m3u8|mp4)(?:\?[^\s"'<>\\]*)?/i.exec(text);
    if (m) found = m[0];
  }
  if (!found) {
    var esc = /https?:\\\/\\\/[^\s"'<>]+?\.(?:m3u8|mp4)[^\s"'<>]*/i.exec(text);
    if (esc) found = esc[0].split('\\/').join('/');
  }
  return found || '';
}
function __hkResolvePlayPage(url, headers) {
  var target = String(url || '');
  var opts;
  if (headers && typeof headers === 'object') opts = { headers: headers };
  var html = '';
  try {
    var raw = opts ? fetch(target, opts) : fetch(target);
    html = String(raw == null ? '' : raw);
  } catch (e) { html = ''; }
  var found = __hkPlayUrlFromHtml(html, target);
  if (!found) {
    var fm = /<iframe[^>]+src\s*=\s*["']([^"']+)["']/i.exec(html || '');
    if (fm) {
      var inner = __hkResolveUrl(target, fm[1]);
      if (inner && inner !== target) {
        var html2 = '';
        try {
          var raw2 = opts ? fetch(inner, opts) : fetch(inner);
          html2 = String(raw2 == null ? '' : raw2);
        } catch (e) { html2 = ''; }
        found = __hkPlayUrlFromHtml(html2, inner);
      }
    }
  }
  setResult(found ? [{ title: '正片', url: found, col_type: 'text_2' }] : []);
}

// ---------- Java 桥子集（三期） ----------
// 市面规则（含瓜子影视签名链）在 QuickJS 里调 java/javax 做
// AES/RSA/摘要：一期运行时有、二期垫片缺，三期按运行时同口径补：
// 字节数组用普通 JS 数组（有符号字节，与规则的 _jbytes/_pbytes
// 互转约定一致）；AES 走垫片已注入的 CryptoJS，RSA 用 BigInt
// DER 解析 + PKCS#1 v1.5（与一期运行时垫片同实现口径）。
function __hkJavaBytes(x) {
  if (x == null) return [];
  if (typeof x === 'string') return __hkUtf8Encode(x);
  var out = [];
  for (var i = 0; i < x.length; i++) out.push(x[i] & 255);
  return out;
}
function __hkJavaSigned(bytes) {
  var out = [];
  for (var i = 0; i < bytes.length; i++) {
    var b = bytes[i] & 255;
    out.push(b >= 128 ? b - 256 : b);
  }
  return out;
}
function __hkUtf8Encode(s) {
  var out = [];
  s = String(s);
  for (var i = 0; i < s.length; i++) {
    var c = s.charCodeAt(i);
    if (c < 128) out.push(c);
    else if (c < 2048) out.push(192 | (c >> 6), 128 | (c & 63));
    else if (c >= 0xD800 && c <= 0xDBFF && i + 1 < s.length) {
      var cp = 0x10000 + ((c - 0xD800) << 10) + (s.charCodeAt(++i) - 0xDC00);
      out.push(240 | (cp >> 18), 128 | ((cp >> 12) & 63),
          128 | ((cp >> 6) & 63), 128 | (cp & 63));
    } else {
      out.push(224 | (c >> 12), 128 | ((c >> 6) & 63), 128 | (c & 63));
    }
  }
  return out;
}
function __hkWaFromBytes(bytes) {
  return CryptoJS.enc.Hex.parse(__hkBytesToHex(bytes));
}
function __hkBytesFromWa(wa) {
  var out = [];
  var words = wa.words || [];
  var sig = wa.sigBytes || 0;
  for (var i = 0; i < sig; i++) {
    out.push((words[i >>> 2] >>> (24 - (i % 4) * 8)) & 255);
  }
  return out;
}
function JavaSecretKeySpec(bytes, algo) {
  this.keyBytes = __hkJavaBytes(bytes);
  this.algorithm = String(algo || 'AES');
}
function JavaIvParameterSpec(bytes) { this.ivBytes = __hkJavaBytes(bytes); }
function JavaMessageDigest(algo) {
  this.algo = String(algo || '').toUpperCase().replace(/-/g, '');
  this.buf = [];
}
JavaMessageDigest.getInstance = function (algo) {
  return new JavaMessageDigest(algo);
};
JavaMessageDigest.prototype.update = function (data) {
  var b = __hkJavaBytes(data);
  for (var i = 0; i < b.length; i++) this.buf.push(b[i]);
};
JavaMessageDigest.prototype.digest = function (data) {
  if (data !== undefined) this.update(data);
  var bytes;
  if (this.algo === 'MD5') bytes = __hkBytesFromWa(CryptoJS.MD5(__hkWaFromBytes(this.buf)));
  else if (this.algo === 'SHA1' || this.algo === 'SHA') bytes = __hkBytesFromWa(CryptoJS.SHA1(__hkWaFromBytes(this.buf)));
  else if (this.algo === 'SHA256') bytes = __hkBytesFromWa(CryptoJS.SHA256(__hkWaFromBytes(this.buf)));
  else if (this.algo === 'SHA512') bytes = __hkBytesFromWa(CryptoJS.SHA512(__hkWaFromBytes(this.buf)));
  else throw new Error('MessageDigest 不支持：' + this.algo);
  this.buf = [];
  return __hkJavaSigned(bytes);
};
JavaMessageDigest.prototype.reset = function () { this.buf = []; };
function __hkDerTlv(bytes, off) {
  var lenByte = bytes[off + 1];
  var len = 0;
  var head = 2;
  if (lenByte < 0x80) { len = lenByte; }
  else {
    var n = lenByte & 0x7f;
    head = 2 + n;
    for (var i = 0; i < n; i++) len = len * 256 + bytes[off + 2 + i];
  }
  return {
    tag: bytes[off], start: off + head, len: len,
    end: off + head + len, next: off + head + len
  };
}
function __hkDerKids(bytes, tlv) {
  var out = [];
  var pos = tlv.start;
  while (pos < tlv.end) { var c = __hkDerTlv(bytes, pos); out.push(c); pos = c.next; }
  return out;
}
function __hkDerInt(bytes, tlv) {
  var v = 0n;
  for (var i = tlv.start; i < tlv.end; i++) v = v * 256n + BigInt(bytes[i] & 255);
  return v;
}
function __hkBytesToBig(bytes) {
  var v = 0n;
  for (var i = 0; i < bytes.length; i++) v = v * 256n + BigInt(bytes[i] & 255);
  return v;
}
function __hkBigToBytes(v, k) {
  var out = new Array(k);
  for (var i = k - 1; i >= 0; i--) { out[i] = Number(v & 0xffn); v = v >> 8n; }
  return out;
}
function __hkModExp(base, exp, mod) {
  var result = 1n;
  var b = base % mod;
  var e = exp;
  while (e > 0n) {
    if (e & 1n) result = (result * b) % mod;
    e = e >> 1n;
    b = (b * b) % mod;
  }
  return result;
}
function __hkRsaKeyBytes(n) {
  var k = 0;
  var v = n;
  while (v > 0n) { k++; v = v >> 8n; }
  return k;
}
function JavaX509EncodedKeySpec(bytes) {
  this.encoded = __hkJavaBytes(bytes);
}
JavaX509EncodedKeySpec.prototype.getEncoded = function () {
  return __hkJavaSigned(this.encoded);
};
function JavaPKCS8EncodedKeySpec(bytes) {
  this.encoded = __hkJavaBytes(bytes);
}
JavaPKCS8EncodedKeySpec.prototype.getEncoded = function () {
  return __hkJavaSigned(this.encoded);
};
function JavaKeyFactory(algo) {
  if (String(algo || '').toUpperCase() !== 'RSA') {
    throw new Error('KeyFactory 不支持：' + algo);
  }
  this.algo = 'RSA';
}
JavaKeyFactory.getInstance = function (algo) { return new JavaKeyFactory(algo); };
JavaKeyFactory.prototype.generatePublic = function (spec) {
  var bytes = spec && spec.encoded ? spec.encoded : __hkJavaBytes(spec);
  var outer = __hkDerKids(bytes, __hkDerTlv(bytes, 0));
  var bitStr = outer[1];
  var seq = __hkDerKids(bytes, __hkDerTlv(bytes, bitStr.start + 1));
  var n = __hkDerInt(bytes, seq[0]);
  var e = __hkDerInt(bytes, seq[1]);
  return { __rsaKey: true, n: n, e: e, d: null, k: __hkRsaKeyBytes(n) };
};
JavaKeyFactory.prototype.generatePrivate = function (spec) {
  var bytes = spec && spec.encoded ? spec.encoded : __hkJavaBytes(spec);
  var outer = __hkDerKids(bytes, __hkDerTlv(bytes, 0));
  var oct = outer[2];
  var inner = bytes.slice(oct.start, oct.end);
  var seq = __hkDerKids(inner, __hkDerTlv(inner, 0));
  var n = __hkDerInt(inner, seq[1]);
  return {
    __rsaKey: true,
    n: n,
    e: __hkDerInt(inner, seq[2]),
    d: __hkDerInt(inner, seq[3]),
    k: __hkRsaKeyBytes(n)
  };
};
function __hkRsaDoFinal(cipher, data) {
  var key = cipher.keySpec;
  if (!key || !key.__rsaKey) throw new Error('RSA 密钥不对');
  var bytes = __hkJavaBytes(data);
  var k = key.k;
  if (cipher.mode === JavaCipher.ENCRYPT_MODE) {
    if (!key.e) throw new Error('RSA 公钥缺失');
    var psLen = k - bytes.length - 3;
    if (psLen < 8) throw new Error('RSA 数据太长');
    var em = [0, 2];
    for (var i = 0; i < psLen; i++) {
      var r = 0;
      while (r === 0) r = Math.floor(Math.random() * 256);
      em.push(r);
    }
    em.push(0);
    for (var j = 0; j < bytes.length; j++) em.push(bytes[j]);
    return __hkJavaSigned(__hkBigToBytes(__hkModExp(__hkBytesToBig(em), key.e, key.n), k));
  }
  var exp = key.d || key.e;
  if (!exp) throw new Error('RSA 私钥缺失');
  var m = __hkModExp(__hkBytesToBig(bytes), exp, key.n);
  var emBytes = __hkBigToBytes(m, k);
  var sep = -1;
  for (var s2 = 2; s2 < emBytes.length; s2++) {
    if (emBytes[s2] === 0) { sep = s2; break; }
  }
  if (emBytes[0] !== 0 || sep < 0) throw new Error('RSA 解密填充不对');
  return __hkJavaSigned(emBytes.slice(sep + 1));
}
function JavaCipher(transformation) {
  this.transformation = String(transformation || '');
  this.mode = 0;
  this.keySpec = null;
  this.ivSpec = null;
}
JavaCipher.getInstance = function (transformation) {
  return new JavaCipher(transformation);
};
JavaCipher.ENCRYPT_MODE = 1;
JavaCipher.DECRYPT_MODE = 2;
JavaCipher.prototype.init = function (mode, keySpec, ivSpec) {
  this.mode = mode;
  this.keySpec = keySpec;
  this.ivSpec = ivSpec || null;
};
JavaCipher.prototype.doFinal = function (data) {
  if (this.transformation.indexOf('RSA') === 0) {
    return __hkRsaDoFinal(this, data);
  }
  var t = this.transformation;
  var mode = CryptoJS.mode.CBC;
  if (/ECB/i.test(t)) mode = CryptoJS.mode.ECB;
  else if (/CTR/i.test(t)) mode = CryptoJS.mode.CTR;
  var padding = CryptoJS.pad.Pkcs7;
  if (/NoPadding/i.test(t)) padding = CryptoJS.pad.NoPadding;
  else if (/ZeroPadding/i.test(t)) padding = CryptoJS.pad.ZeroPadding;
  var cfg = { mode: mode, padding: padding };
  if (this.ivSpec) cfg.iv = __hkWaFromBytes(this.ivSpec.ivBytes);
  var keyWA = __hkWaFromBytes(this.keySpec ? this.keySpec.keyBytes : []);
  var bytes = __hkJavaBytes(data);
  var out;
  if (this.mode === JavaCipher.ENCRYPT_MODE) {
    out = CryptoJS.AES.encrypt(__hkWaFromBytes(bytes), keyWA, cfg).ciphertext;
  } else {
    out = CryptoJS.AES.decrypt(
        CryptoJS.lib.CipherParams.create({ ciphertext: __hkWaFromBytes(bytes) }),
        keyWA, cfg);
  }
  return __hkJavaSigned(__hkBytesFromWa(out));
};
var java = {
  security: {
    KeyFactory: JavaKeyFactory,
    MessageDigest: JavaMessageDigest,
    spec: {
      X509EncodedKeySpec: JavaX509EncodedKeySpec,
      PKCS8EncodedKeySpec: JavaPKCS8EncodedKeySpec
    }
  },
  lang: {
    Byte: { TYPE: 'byte' },
    Thread: { sleep: function (ms) { sleep(ms); } },
    reflect: {
      Array: {
        newInstance: function (type, n) {
          var a = new Array(n);
          for (var i = 0; i < n; i++) a[i] = 0;
          return a;
        }
      }
    }
  }
};
var javax = {
  crypto: {
    Cipher: JavaCipher,
    spec: {
      SecretKeySpec: JavaSecretKeySpec,
      IvParameterSpec: JavaIvParameterSpec
    }
  }
};
var Packages = { java: java, javax: javax };
''';

/// 官方默认 UA（hiker-miniapp-spec/data/api-semantics.json
/// constants 原文：uaMobile / uaPc）。
const haikuoDefaultMobileUa =
    'Mozilla/5.0 (Linux; Android 15; 2407FRK8EC Build/AP3A.240617.008; wv) '
    'AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 '
    'Chrome/128.0.6613.127 Mobile Safari/537.36';
const haikuoDefaultPcUa =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

/// 规则 `ua` 字段是关键字（pc/mobile）或完整 UA 串：
///  - `pc` → 当前 UA 取 PC 端，移动端仍为官方默认；
///  - `mobile`/空 → 当前 UA 取移动端；
///  - 完整串 → 当移动端 UA（PC 端恒为官方默认）。
/// 旧实现把关键字原文（'pc'/'mobile'）直接当 User-Agent 发出去，
/// 服务端拿到的是字面量 'pc'，本次随 MOBILE_UA/PC_UA 注入一并修正。
String haikuoResolveMobileUa(String ua) {
  final u = ua.trim();
  if (u.isEmpty || u == 'mobile' || u == 'pc') return haikuoDefaultMobileUa;
  return u;
}

String haikuoResolveCurrentUa(String ua) {
  final u = ua.trim();
  if (u == 'pc') return haikuoDefaultPcUa;
  if (u.isEmpty || u == 'mobile') return haikuoDefaultMobileUa;
  return u;
}

/// 组装一次规则求值的完整脚本。
///
/// [op] 只用于失败归因，不进脚本。普通形态跑 [mainScript]
/// （已剥 `js:` 前缀的规则脚本）；[lazyCode] 非空时进 lazy 形态：
/// 以 [lazyInput] 为全局 `input` 求值该段代码、结果走信封 `lazy` 字段。
///
/// MY_TICKET / MY_PRE_LINE（官方口径）：
/// - `MY_TICKET`：[ticket] 未传时按 [programId] + 规则标题向票据登记
///   取一把进程内稳定的票据（同名不同体票据不同）；无 programId 时
///   发一把一次性票据。票据注入在 `MY_RULE` 之后、用户脚本之前。
/// - `MY_PRE_LINE`：用户脚本之前的前导行数，前置在整支脚本第 1 行；
///   报错行号按 `N - MY_PRE_LINE - 1` 换算回用户行号（见
///   `haikuoRealLineNumber`）。信封另回 `myVars`（进程内 myVar 表，
///   永不落盘）与 `error`（`setError` 记账）。
String buildHaikuoEvalScript({
  required String cryptoFactorySource,
  required Map<String, dynamic> vars,
  required String myUrl,
  required int page,
  required String cls,
  String keyword = '',
  // MY_TYPE：宿主全局，运行页口径 home（列表）/ search（搜索）；客户端缺省 home，
  // 搜索调用方传 search。Hanime1 子页规则读 MY_TYPE == 'home' 分支，缺了即炸。
  String type = 'home',
  required Map<String, dynamic> rule,
  String ua = '',
  String preRule = '',
  String mainScript = '',
  String lazyCode = '',
  String lazyInput = '',
  // 声明式引用局部函数（1281 fill4）：lazy 求值是新鲜作用域，
  // 规则脚本顶层的函数/字面量变量由调用方抽好从这里拼入；
  // 只在 lazy 形态拼（preRule 之后、input 与 lazy 求值之前），
  // 普通求值跑主脚本本身，不受影响。URL 形态不变。
  String scopeScript = '',
  // 三期：规则自带 pages 子页（path → 代码），$.require 先查本地；
  // 筛选三件（地区/年份/排序）随分类请求回灌（全局 + 模板代入）。
  Map<String, String> pages = const {},
  String area = '',
  String year = '',
  String sort = '',
  // 逆向 LeeHikeView 那套运行时里的 DOM 层（DOM.js + HTMLParser.js）：
  // 只有规则自己 new DOMParser() 时才由调用方传进来，没用到就是空串。
  String runtimeSource = '',
  // MY_TICKET：调用方不传时按 programId + 规则标题取票据。
  String programId = '',
  String? ticket,
  // 本次求值注入的 myVar 快照（调用方按票据从进程内表取）。
  Map<String, dynamic> myVars = const {},
}) {
  final ruleTitle = '${rule['title'] ?? ''}';
  final resolvedTicket =
      ticket ??
      (programId.isNotEmpty
          ? HaikuoTicketRegistry.instance.ticketForProgram(
              programId,
              ruleTitle,
            )
          : HaikuoTicketRegistry.instance.issueTicket(ruleTitle));
  final head = StringBuffer()
    ..writeln('var __HK_NATIVE = { setResult: setResult, fetch: fetch, '
        'request: request, pdfa: pdfa, pdfh: pdfh, pd: pd };')
    ..writeln('var __HK_VARS = ${jsonEncode(vars)};')
    ..writeln('var __HK_MY_VARS = ${jsonEncode(myVars)};')
    ..writeln('var __HK_MOBILE_UA = ${jsonEncode(haikuoResolveMobileUa(ua))};')
    ..writeln('var __HK_PC_UA = ${jsonEncode(haikuoDefaultPcUa)};')
    ..writeln('var __HK_UA = ${jsonEncode(haikuoResolveCurrentUa(ua))};')
    ..writeln('var __HK_CTX = { cls: ${jsonEncode(cls)}, '
        'page: $page, keyword: ${jsonEncode(keyword)}, '
        'area: ${jsonEncode(area)}, year: ${jsonEncode(year)}, '
        'sort: ${jsonEncode(sort)} };')
    ..writeln('var __HK_PAGES = ${jsonEncode(pages)};');
  if (cryptoFactorySource.isNotEmpty) {
    head.writeln(cryptoFactorySource);
  }
  if (runtimeSource.isNotEmpty) {
    head.writeln(runtimeSource);
  }
  head
    ..writeln(haikuoJsPrelude)
    ..writeln('var MY_URL = ${jsonEncode(myUrl)};')
    ..writeln('var MY_PAGE = $page;')
    ..writeln('var MY_TYPE = ${jsonEncode(type)};')
    ..writeln('var MY_KEYWORD = ${jsonEncode(keyword)};')
    ..writeln('var MY_RULE = ${jsonEncode(rule)};')
    ..writeln('const MY_TICKET = ${jsonEncode(resolvedTicket)};')
    ..writeln('var MY_UA = JSON.parse(getUaObject());')
    ..writeln('var MOBILE_UA = MY_UA.mobileUa;')
    ..writeln('var PC_UA = MY_UA.pcUa;')
    ..writeln('var fyclass = ${jsonEncode(cls)};')
    ..writeln('var fyarea = ${jsonEncode(area)};')
    ..writeln('var fyyear = ${jsonEncode(year)};')
    ..writeln('var fysort = ${jsonEncode(sort)};')
    // config 绑定：规则若自带 path=config 的子页，取其导出作全局
    // config（聚影√/聚阅√ 的 find_rule 首行即 require(config.依赖)，
    // preRule 里也要读 config.依赖——必须在 preRule 之前绑好；
    // 没有 config 子页时 require 回 {}，不发网、不报错）。
    ..writeln('var config = {};')
    ..writeln('try { var __hkCfg = require("hiker://page/config"); '
        'if (__hkCfg && typeof __hkCfg === "object") config = __hkCfg; } catch (e) {}');
  // preRule 单独间接 eval（聚BT 缺口）：官方 preRule 与 find_rule
  // 是两次求值，各自顶层 let/const 不共享——preRule 里 `let datas`
  // 与 find_rule 里 `let datas` 在官方不冲突；壳内原来把两者拼进
  // 同一支脚本，顶层重声明直接 SyntaxError 整页打不开。改成
  // (0, eval)(pre) 后：var 与函数声明仍进全局（find_rule 可见，
  // 与官方一致），let/const 只活在本次 eval 词法环境里。
  // MY_PRE_LINE 照常计 head 行数（pre 只占一行），主脚本行号
  // 换算不受影响。
  final pre = stripHaikuoJsPrefix(preRule);
  if (pre.isNotEmpty) head.writeln('(0, eval)(${jsonEncode(pre)});');
  final userPart = StringBuffer();
  if (lazyCode.isNotEmpty) {
    final scope = scopeScript.trim();
    if (scope.isNotEmpty) userPart.writeln(scope);
    userPart
      ..writeln('var input = ${jsonEncode(lazyInput)};')
      ..writeln('var __HK_LAZY_SET = false;')
      ..writeln('var __HK_LAZY_VALUE = undefined;')
      ..writeln('try { __HK_LAZY_VALUE = (0, eval)(${jsonEncode(lazyCode)}); '
          '__HK_LAZY_SET = true; } catch (e) { '
          'throw new Error("lazy 解析失败：" + e); }');
  } else {
    userPart.writeln(stripHaikuoJsPrefix(mainScript));
  }
  const tail = r'''
;(function () {
  try { __HK_VARS['__hk_storage0__'] = JSON.stringify(storage0); } catch (e) {}
  try { __HK_VARS['__hk_files__'] = JSON.stringify(__HK_FILES); } catch (e) {}
  var env = { __hkEnvelope: 1, vars: __HK_VARS, myVars: __HK_MY_VARS };
  if (typeof __HK_ERROR !== 'undefined' && __HK_ERROR) env.error = __HK_ERROR;
  if (typeof __HK_RESULT_SET !== 'undefined' && __HK_RESULT_SET) env.items = __HK_RESULT;
  if (typeof __HK_LAZY_SET !== 'undefined' && __HK_LAZY_SET) env.lazy = __HK_LAZY_VALUE;
  __HK_NATIVE.setResult(env);
})();''';
  // MY_PRE_LINE = 用户脚本之前的前导行数（不含本行自身）：
  // 前置本行后，用户脚本首行在第 MY_PRE_LINE + 2 行，报错行 N
  // 换算回用户行号正好是 N - MY_PRE_LINE - 1（官方公式）。
  final preLine = '\n'.allMatches(head.toString()).length;
  return 'const MY_PRE_LINE = $preLine;\n$head$userPart$tail';
}

/// 从候选规则脚本里只抽顶层声明，拼成 lazy 求值用的作用域脚本。
///
/// 只留两类，且都要求在顶层（大括号深度 0，不在任何函数/块内）：
/// - `function 名(…) {…}` 全文（含 `async function`），无副作用可全量带；
/// - `var/let/const 名 = <字面量>`：字符串/数字/布尔/null/undefined、
///   不含调用的模板外字面量、对象/数组字面量；初始化含 `(` 调用、
///   `=>`、`$\{` 插值、`await`/`yield` 的一律跳过；无初始化、
///   解构、标识符/成员引用初始化的也跳过。
///
/// 跨脚本同名以后者为准（先胜出），与组装脚本自身全局重名的
/// （`input`/`fetch`/`setResult`…）跳过——规则侧重声明会抢掉
/// 宿主实现或让后拼的 `var input` 报重声明。非 JS 形态（选择器
/// 链等）自然抽不到东西，回空串。`js:` 前缀先剥。
String extractHaikuoTopLevelScope(Iterable<String> scripts) {
  final seen = <String>{};
  final out = <String>[];
  for (final raw in scripts) {
    final scanner = _HaikuoScopeScanner(stripHaikuoJsPrefix(raw));
    for (final decl in scanner.scan()) {
      if (decl.name.isEmpty || _haikuoScopeReserved.contains(decl.name)) {
        continue;
      }
      if (!seen.add(decl.name)) continue;
      out.add(decl.text);
    }
  }
  return out.join('\n');
}

/// 引擎注入名：作用域脚本里出现这些名字时跳过。
const Set<String> _haikuoScopeReserved = {
  r'$',
  'input',
  'MY_URL',
  'MY_PAGE',
  'MY_TYPE',
  'MY_UA',
  'MOBILE_UA',
  'PC_UA',
  'MY_KEYWORD',
  'MY_RULE',
  'MY_TICKET',
  'MY_PRE_LINE',
  'config',
  '__hkCfg',
  'fyclass',
  'fyarea',
  'fyyear',
  'fysort',
  'setResult',
  'fetch',
  'request',
  'pdfa',
  'pdfh',
  'pd',
  'putVar',
  'getVar',
  'clearVar',
  'listVarKeys',
  'putMyVar',
  'getMyVar',
  'clearMyVar',
  'listMyVarKeys',
  'setItem',
  'getItem',
  'removeItem',
  'clearItem',
  'toast',
  'confirm',
  'refreshPage',
  'setPageTitle',
  'storage0',
  'CryptoJS',
  'getCryptoJS',
  'java',
  'javax',
  'Packages',
  'DOMParser',
  'window',
  'globalThis',
  '__HK_NATIVE',
  '__HK_VARS',
  '__HK_MY_VARS',
  '__HK_MOBILE_UA',
  '__HK_PC_UA',
  '__HK_UA',
  '__HK_CTX',
  '__HK_PAGES',
  '__HK_RESULT',
  '__HK_RESULT_SET',
  '__HK_LAZY_SET',
  '__HK_LAZY_VALUE',
};

/// 抽出的一条顶层声明：名字（去重与保留名判断用）与原文。
class _HaikuoScopeDecl {
  const _HaikuoScopeDecl(this.name, this.text);
  final String name;
  final String text;
}

/// 毒声明检查里的一块作用域：记本块的 let/const 名、var 名、
/// 函数声明名（var 与 var、函数声明与形参重名合法，不记冲突）。
class _HaikuoLexBlock {
  final Set<String> lexical = {};
  final Set<String> vars = {};
  final Set<String> funcs = {};
}

/// 顶层声明扫描器：单遍走字符，字符串/模板/注释/正则字面量
/// 里的括号一律不计深度，只认深度 0 处的声明。
class _HaikuoScopeScanner {
  _HaikuoScopeScanner(this._src);

  final String _src;
  int _i = 0;

  /// 上一个有效记号的种类：ident/number/punct/none。`/`
  /// 是正则还是除法就看它（标识符/数字/`)`/`]`之后是除法）。
  String _prevKind = 'none';
  String _prevText = '';

  bool get _eof => _i >= _src.length;
  String _ch([int off = 0]) =>
      _i + off < _src.length ? _src[_i + off] : '';

  static bool _isIdentStart(String c) {
    if (c.isEmpty) return false;
    final u = c.codeUnitAt(0);
    return (u >= 65 && u <= 90) ||
        (u >= 97 && u <= 122) ||
        u == 95 ||
        u == 36 ||
        u >= 0x80;
  }

  static bool _isIdentPart(String c) {
    if (c.isEmpty) return false;
    final u = c.codeUnitAt(0);
    return _isIdentStart(c) || (u >= 48 && u <= 57);
  }

  static bool _isDigit(String c) {
    if (c.isEmpty) return false;
    final u = c.codeUnitAt(0);
    return u >= 48 && u <= 57;
  }

  /// 空白与注释。返回是否前进过。
  bool _skipTrivia() {
    var moved = false;
    while (!_eof) {
      final c = _ch();
      if (c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\f') {
        _i++;
        moved = true;
        continue;
      }
      if (c == '/' && _ch(1) == '/') {
        while (!_eof && _ch() != '\n') {
          _i++;
        }
        moved = true;
        continue;
      }
      if (c == '/' && _ch(1) == '*') {
        _i += 2;
        while (!_eof && !(_ch() == '*' && _ch(1) == '/')) {
          _i++;
        }
        if (!_eof) _i += 2;
        moved = true;
        continue;
      }
      break;
    }
    return moved;
  }

  /// 读一个标识符/关键字（调用前已确认开头是标识符起首）。
  String _readIdent() {
    final start = _i;
    while (!_eof && _isIdentPart(_ch())) {
      _i++;
    }
    final text = _src.substring(start, _i);
    _prevKind = 'ident';
    _prevText = text;
    return text;
  }

  /// 从当前位置看，接下来的记号是不是关键字 [word]（词界检查）。
  bool _peekKeyword(String word) {
    if (!_src.startsWith(word, _i)) return false;
    final after = _i + word.length;
    if (after < _src.length && _isIdentPart(_src[after])) return false;
    return true;
  }

  /// 跳过字符串字面量（调用前当前字符是 `'` 或 `"`）。
  void _skipString() {
    final quote = _ch();
    _i++;
    while (!_eof) {
      final c = _ch();
      if (c == '\\') {
        _i += 2;
        continue;
      }
      if (c == quote) {
        _i++;
        break;
      }
      if (c == '\n') break;
      _i++;
    }
    _prevKind = 'punct';
    _prevText = quote;
  }

  /// 跳过模板字面量（调用前当前字符是反引号），`${…}` 内
  /// 嵌的代码按大括号配对跳，里面可再嵌字符串与模板。
  void _skipTemplate() {
    _i++;
    while (!_eof) {
      final c = _ch();
      if (c == '\\') {
        _i += 2;
        continue;
      }
      if (c == '`') {
        _i++;
        break;
      }
      if (c == r'$' && _ch(1) == '{') {
        _i += 2;
        _skipTemplateExpr();
        continue;
      }
      _i++;
    }
    _prevKind = 'punct';
    _prevText = '`';
  }

  /// 模板 `${` 之后的代码，跳到配对的 `}`。
  void _skipTemplateExpr() {
    var depth = 1;
    while (!_eof && depth > 0) {
      final c = _ch();
      if (c == "'" || c == '"') {
        _skipString();
        continue;
      }
      if (c == '`') {
        _skipTemplate();
        continue;
      }
      if (c == '/' && _ch(1) == '/') {
        while (!_eof && _ch() != '\n') {
          _i++;
        }
        continue;
      }
      if (c == '/' && _ch(1) == '*') {
        _i += 2;
        while (!_eof && !(_ch() == '*' && _ch(1) == '/')) {
          _i++;
        }
        if (!_eof) _i += 2;
        continue;
      }
      if (c == '/' && _looksLikeRegex()) {
        _skipRegex();
        continue;
      }
      if (c == '{') depth++;
      if (c == '}') depth--;
      if (depth > 0) {
        _prevKind = 'punct';
        _prevText = c;
      }
      _i++;
    }
    _prevKind = 'punct';
    _prevText = '}';
  }

  /// 当前 `/` 是正则字面量开头吗（除法时回 false）。
  bool _looksLikeRegex() {
    if (_prevKind == 'ident' || _prevKind == 'number') return false;
    if (_prevKind == 'punct' &&
        (_prevText == ')' || _prevText == ']' || _prevText == '}')) {
      return false;
    }
    return true;
  }

  /// 跳过正则字面量（调用前当前字符是 `/` 且已判定为正则）。
  void _skipRegex() {
    _i++;
    var inClass = false;
    while (!_eof) {
      final c = _ch();
      if (c == '\\') {
        _i += 2;
        continue;
      }
      if (c == '[') inClass = true;
      if (c == ']') inClass = false;
      if (c == '/' && !inClass) {
        _i++;
        break;
      }
      if (c == '\n') break;
      _i++;
    }
    while (!_eof && _isIdentPart(_ch())) {
      _i++;
    }
    _prevKind = 'punct';
    _prevText = '/';
  }

  /// 跳过一对配对括号（调用前当前字符是开括号），返回
  /// 闭括号之后的位置；括号不配对时停在文末。
  void _skipBalanced(String open, String close) {
    final openCh = open;
    final closeCh = close;
    var depth = 0;
    while (!_eof) {
      final c = _ch();
      if (c == "'" || c == '"') {
        _skipString();
        continue;
      }
      if (c == '`') {
        _skipTemplate();
        continue;
      }
      if (c == '/' && _ch(1) == '/') {
        while (!_eof && _ch() != '\n') {
          _i++;
        }
        continue;
      }
      if (c == '/' && _ch(1) == '*') {
        _i += 2;
        while (!_eof && !(_ch() == '*' && _ch(1) == '/')) {
          _i++;
        }
        if (!_eof) _i += 2;
        continue;
      }
      if (c == '/' && _looksLikeRegex()) {
        _skipRegex();
        continue;
      }
      if (c == openCh) depth++;
      if (c == closeCh) {
        depth--;
        if (depth == 0) {
          _i++;
          _prevKind = 'punct';
          _prevText = closeCh;
          return;
        }
      }
      if (depth > 0) {
        _prevKind = 'punct';
        _prevText = c;
      }
      _i++;
    }
  }

  /// 读一条顶层函数声明（调用前当前字符在 `function` 或
  /// `async` 上）。不成形回 null，光标不保证位置。
  _HaikuoScopeDecl? _tryFunction() {
    final start = _i;
    if (_peekKeyword('async')) {
      _readIdent();
      _skipTrivia();
    }
    if (!_peekKeyword('function')) {
      _i = start;
      return null;
    }
    _readIdent();
    _skipTrivia();
    if (_ch() == '*') _i++;
    _skipTrivia();
    if (!_isIdentStart(_ch())) {
      _i = start;
      return null;
    }
    final name = _readIdent();
    _skipTrivia();
    if (_ch() != '(') {
      _i = start;
      return null;
    }
    _skipBalanced('(', ')');
    _skipTrivia();
    if (_ch() != '{') {
      _i = start;
      return null;
    }
    _skipBalanced('{', '}');
    final text = _src.substring(start, _i).trim();
    if (_functionDeclIsPoisoned(text)) {
      // 解析期毒声明（如形参与体内 let 重名）：在 QuickJS/
      // node 里解析整支组装脚本时直接 SyntaxError，一条坏
      // 声明会毒化全部作用域，抽取时跳过（客户端另有
      // 无作用域重跑的兜底）。
      _i = start;
      return null;
    }
    return _HaikuoScopeDecl(name, text);
  }

  /// 函数声明全文是不是解析期毒声明：形参与体内 let/const
  /// 重名、同一块里 let/const 与 var/函数声明重名、同一块
  /// 里 let/const 重名——在 JS 里全是解析期 SyntaxError。
  static bool _functionDeclIsPoisoned(String text) {
    final scanner = _HaikuoScopeScanner(text);
    return scanner._checkFunctionPoison();
  }

  /// 在本扫描器（内容是一条函数声明全文）上做毒声明检查。
  bool _checkFunctionPoison() {
    _skipTrivia();
    if (_peekKeyword('async')) {
      _readIdent();
      _skipTrivia();
    }
    if (!_peekKeyword('function')) return false;
    _readIdent();
    _skipTrivia();
    if (_ch() == '*') _i++;
    _skipTrivia();
    if (_isIdentStart(_ch())) _readIdent();
    _skipTrivia();
    if (_ch() != '(') return false;
    final parenStart = _i;
    _skipBalanced('(', ')');
    final params = <String>{};
    for (final part in _src.substring(parenStart + 1, _i - 1).split(',')) {
      final head = part.trim().split(RegExp(r'[\s=]')).first;
      if (head.isNotEmpty && _isIdentStart(head[0])) params.add(head);
    }
    _skipTrivia();
    if (_ch() != '{') return false;
    _i++;
    final stack = <_HaikuoLexBlock>[_HaikuoLexBlock()];
    while (!_eof && stack.isNotEmpty) {
      _skipTrivia();
      if (_eof) break;
      final c = _ch();
      if (c == "'" || c == '"') {
        _skipString();
        continue;
      }
      if (c == '`') {
        _skipTemplate();
        continue;
      }
      if (c == '/' && _looksLikeRegex()) {
        _skipRegex();
        continue;
      }
      if (c == '{') {
        stack.add(_HaikuoLexBlock());
        _prevKind = 'punct';
        _prevText = '{';
        _i++;
        continue;
      }
      if (c == '}') {
        stack.removeLast();
        _prevKind = 'punct';
        _prevText = '}';
        _i++;
        continue;
      }
      if (c == '(' || c == '[') {
        _skipBalanced(c, c == '(' ? ')' : ']');
        continue;
      }
      if (_isIdentStart(c)) {
        if (_peekKeyword('let') || _peekKeyword('const')) {
          _readIdent();
          if (_readLexicalDecl(stack, params)) return true;
          continue;
        }
        if (_peekKeyword('var')) {
          _readIdent();
          if (_readVarDecl(stack)) return true;
          continue;
        }
        if (_peekKeyword('function')) {
          _readIdent();
          _skipTrivia();
          if (_ch() == '*') _i++;
          _skipTrivia();
          if (_isIdentStart(_ch())) {
            final name = _readIdent();
            if (stack.last.lexical.contains(name)) return true;
            stack.last.funcs.add(name);
          }
          continue;
        }
        _readIdent();
        continue;
      }
      if (_isDigit(c)) {
        while (!_eof && (_isIdentPart(_ch()) || _ch() == '.')) {
          _i++;
        }
        _prevKind = 'number';
        _prevText = '';
        continue;
      }
      _prevKind = 'punct';
      _prevText = c;
      _i++;
    }
    return false;
  }

  /// 读一条 let/const 声明符表（调用前已读完关键字）：
  /// 有词法冲突回 true。
  bool _readLexicalDecl(List<_HaikuoLexBlock> stack, Set<String> params) {
    while (true) {
      _skipTrivia();
      if (!_isIdentStart(_ch())) {
        _skipToDeclEnd();
        return false;
      }
      final name = _readIdent();
      final block = stack.last;
      if (block.lexical.contains(name) ||
          block.vars.contains(name) ||
          block.funcs.contains(name) ||
          (stack.length == 1 && params.contains(name))) {
        return true;
      }
      block.lexical.add(name);
      _skipTrivia();
      if (_ch() == '=') {
        _i++;
        _prevKind = 'punct';
        _prevText = '=';
        _skipInitializer();
      }
      _skipTrivia();
      if (_ch() == ',') {
        _i++;
        continue;
      }
      if (_ch() == ';') _i++;
      return false;
    }
  }

  /// 读一条 var 声明符表（调用前已读完关键字）：var 与
  /// 同块 let/const 重名即冲突（var 与 var/形参/函数声明
  /// 重名合法），有冲突回 true。
  bool _readVarDecl(List<_HaikuoLexBlock> stack) {
    while (true) {
      _skipTrivia();
      if (!_isIdentStart(_ch())) {
        _skipToDeclEnd();
        return false;
      }
      final name = _readIdent();
      final block = stack.last;
      if (block.lexical.contains(name)) return true;
      block.vars.add(name);
      _skipTrivia();
      if (_ch() == '=') {
        _i++;
        _prevKind = 'punct';
        _prevText = '=';
        _skipInitializer();
      }
      _skipTrivia();
      if (_ch() == ',') {
        _i++;
        continue;
      }
      if (_ch() == ';') _i++;
      return false;
    }
  }

  /// 读一条顶层 var/let/const 声明里的各声明符，只留字面量
  /// 初始化的；不成形或无可留声明符回空表。调用前当前字符
  /// 在 `var`/`let`/`const` 上。
  List<_HaikuoScopeDecl> _tryVarDecl() {
    final keyword = _readIdent();
    final kept = <_HaikuoScopeDecl>[];
    while (true) {
      _skipTrivia();
      if (!_isIdentStart(_ch())) {
        // 解构等非常形：跳到本声明结束。
        _skipToDeclEnd();
        return kept;
      }
      final name = _readIdent();
      _skipTrivia();
      var init = '';
      if (_ch() == '=') {
        _i++;
        _prevKind = 'punct';
        _prevText = '=';
        _skipTrivia();
        final initStart = _i;
        _skipInitializer();
        init = _src.substring(initStart, _i).trim();
        if (_isLiteralInit(init)) {
          kept.add(_HaikuoScopeDecl(name, '$keyword $name = $init;'));
        }
      }
      _skipTrivia();
      if (_ch() == ',') {
        _i++;
        _prevKind = 'punct';
        _prevText = ',';
        continue;
      }
      if (_ch() == ';') _i++;
      return kept;
    }
  }

  /// 跳到一条声明的 `;`（深度 0 处）或文末。
  void _skipToDeclEnd() {
    var depthParen = 0;
    var depthBracket = 0;
    var depthBrace = 0;
    while (!_eof) {
      final c = _ch();
      if (c == "'" || c == '"') {
        _skipString();
        continue;
      }
      if (c == '`') {
        _skipTemplate();
        continue;
      }
      if (c == '/' && _ch(1) == '/') {
        while (!_eof && _ch() != '\n') {
          _i++;
        }
        continue;
      }
      if (c == '/' && _ch(1) == '*') {
        _i += 2;
        while (!_eof && !(_ch() == '*' && _ch(1) == '/')) {
          _i++;
        }
        if (!_eof) _i += 2;
        continue;
      }
      if (c == '/' && _looksLikeRegex()) {
        _skipRegex();
        continue;
      }
      if (c == '(') depthParen++;
      if (c == ')') depthParen--;
      if (c == '[') depthBracket++;
      if (c == ']') depthBracket--;
      if (c == '{') depthBrace++;
      if (c == '}') depthBrace--;
      if (c == ';' && depthParen == 0 && depthBracket == 0 && depthBrace == 0) {
        _i++;
        return;
      }
      _prevKind = 'punct';
      _prevText = c;
      _i++;
    }
  }

  /// 跳过一个初始化表达式：停在深度 0 的 `,`/`;` 或文末。
  /// 换行不截断（`const a = 1\nfoo()` 会整段吞进初始化，
  /// 含调用即跳过，宁可少抽不多抽）。
  void _skipInitializer() {
    var depthParen = 0;
    var depthBracket = 0;
    var depthBrace = 0;
    while (!_eof) {
      final c = _ch();
      if (c == "'" || c == '"') {
        _skipString();
        continue;
      }
      if (c == '`') {
        _skipTemplate();
        continue;
      }
      if (c == '/' && _ch(1) == '/') {
        while (!_eof && _ch() != '\n') {
          _i++;
        }
        continue;
      }
      if (c == '/' && _ch(1) == '*') {
        _i += 2;
        while (!_eof && !(_ch() == '*' && _ch(1) == '/')) {
          _i++;
        }
        if (!_eof) _i += 2;
        continue;
      }
      if (c == '/' && _looksLikeRegex()) {
        _skipRegex();
        continue;
      }
      if (c == '(') depthParen++;
      if (c == ')') {
        if (depthParen == 0) return;
        depthParen--;
      }
      if (c == '[') depthBracket++;
      if (c == ']') {
        if (depthBracket == 0) return;
        depthBracket--;
      }
      if (c == '{') depthBrace++;
      if (c == '}') {
        if (depthBrace == 0) return;
        depthBrace--;
      }
      if ((c == ',' || c == ';') &&
          depthParen == 0 &&
          depthBracket == 0 &&
          depthBrace == 0) {
        return;
      }
      _prevKind = 'punct';
      _prevText = c;
      _i++;
    }
  }

  /// 初始化是不是字面量：扫描时括号已配对，这里只看
  /// 形态——调用/箭头/插值/await/yield 一律不算字面量。
  /// 另注意 `"a" + x`、`[1] + x` 这类：打头是字面量、
  /// 后面还跟了运算符/标识符的，不是纯字面量，跳过。
  bool _isLiteralInit(String init) {
    final t = init.trim();
    if (t.isEmpty) return false;
    if (RegExp(r'\b(await|yield)\b').hasMatch(t)) return false;
    final first = t[0];
    if (first == '{' || first == '[') {
      final close = first == '{' ? '}' : ']';
      final end = _balancedEnd(t, 0, first, close);
      if (end < 0 || t.substring(end + 1).trim().isNotEmpty) return false;
      return !_literalHasSideEffect(t.substring(0, end + 1));
    }
    if (first == "'" || first == '"' || first == '`') {
      if (first == '`' && t.contains(r'${')) return false;
      final end = _stringEnd(t, 0);
      if (end < 0 || t.substring(end + 1).trim().isNotEmpty) return false;
      return true;
    }
    if (RegExp(r'^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$').hasMatch(t)) {
      return true;
    }
    return t == 'true' ||
        t == 'false' ||
        t == 'null' ||
        t == 'undefined';
  }

  /// 在 [s] 里从 [start] 的开括号找配对闭括号位置（字符串/
  /// 模板/注释/正则里的括号不计）；找不到回 -1。
  int _balancedEnd(String s, int start, String open, String close) {
    var depth = 0;
    var i = start;
    var prevSig = '';
    while (i < s.length) {
      final c = s[i];
      if (c == "'" || c == '"') {
        final end = _stringEnd(s, i);
        if (end < 0) return -1;
        i = end + 1;
        prevSig = 'x';
        continue;
      }
      if (c == '`') {
        final end = _templateEnd(s, i);
        if (end < 0) return -1;
        i = end + 1;
        prevSig = 'x';
        continue;
      }
      if (c == '/' && i + 1 < s.length && s[i + 1] == '/') {
        final nl = s.indexOf('\n', i);
        i = nl < 0 ? s.length : nl + 1;
        continue;
      }
      if (c == '/' && i + 1 < s.length && s[i + 1] == '*') {
        final end = s.indexOf('*/', i + 2);
        if (end < 0) return -1;
        i = end + 2;
        continue;
      }
      if (c == '/' && _slashIsRegex(prevSig)) {
        final end = _regexEnd(s, i);
        if (end < 0) return -1;
        i = end;
        prevSig = 'x';
        continue;
      }
      if (c == open) depth++;
      if (c == close) {
        depth--;
        if (depth == 0) return i;
      }
      if (c != ' ' && c != '\t' && c != '\r' && c != '\n') prevSig = c;
      i++;
    }
    return -1;
  }

  /// 上一个有效字符是 [prev] 时，`/` 是正则开头吗。
  bool _slashIsRegex(String prev) {
    if (prev.isEmpty) return true;
    if (RegExp(r'[A-Za-z0-9_$\])}]').hasMatch(prev)) return false;
    return true;
  }

  /// [s] 里从 [start] 的引号找字符串结尾位置；找不到回 -1。
  int _stringEnd(String s, int start) {
    final quote = s[start];
    var i = start + 1;
    while (i < s.length) {
      final c = s[i];
      if (c == '\\') {
        i += 2;
        continue;
      }
      if (c == quote) return i;
      if (c == '\n') return -1;
      i++;
    }
    return -1;
  }

  /// [s] 里从 [start] 的反引号找模板结尾位置（含 `${…}`，
  /// 有插值也照常跳到结尾）；找不到回 -1。
  int _templateEnd(String s, int start) {
    var i = start + 1;
    while (i < s.length) {
      final c = s[i];
      if (c == '\\') {
        i += 2;
        continue;
      }
      if (c == '`') return i;
      if (c == r'$' && i + 1 < s.length && s[i + 1] == '{') {
        final end = _balancedEnd(s, i + 1, '{', '}');
        if (end < 0) return -1;
        i = end + 1;
        continue;
      }
      i++;
    }
    return -1;
  }

  /// [s] 里从 [start] 的 `/` 找正则结尾之后的位置；找不到回 -1。
  int _regexEnd(String s, int start) {
    var i = start + 1;
    var inClass = false;
    while (i < s.length) {
      final c = s[i];
      if (c == '\\') {
        i += 2;
        continue;
      }
      if (c == '[') inClass = true;
      if (c == ']') inClass = false;
      if (c == '/' && !inClass) {
        i++;
        break;
      }
      if (c == '\n') return -1;
      i++;
    }
    while (i < s.length && _isIdentPart(s[i])) {
      i++;
    }
    return i;
  }

  /// 字面量文本里有没有调用/箭头/模板插值（字符串/注释/
  /// 正则里的不算）：有即不是可安全拼入的纯字面量。
  bool _literalHasSideEffect(String s) {
    var i = 0;
    var prevSig = '';
    while (i < s.length) {
      final c = s[i];
      if (c == "'" || c == '"') {
        final end = _stringEnd(s, i);
        if (end < 0) return true;
        i = end + 1;
        prevSig = 'x';
        continue;
      }
      if (c == '`') {
        final end = _templateEnd(s, i);
        if (end < 0) return true;
        if (s.substring(i, end + 1).contains(r'${')) return true;
        i = end + 1;
        prevSig = 'x';
        continue;
      }
      if (c == '/' && i + 1 < s.length && s[i + 1] == '/') {
        final nl = s.indexOf('\n', i);
        i = nl < 0 ? s.length : nl + 1;
        continue;
      }
      if (c == '/' && i + 1 < s.length && s[i + 1] == '*') {
        final end = s.indexOf('*/', i + 2);
        if (end < 0) return true;
        i = end + 2;
        continue;
      }
      if (c == '/' && _slashIsRegex(prevSig)) {
        final end = _regexEnd(s, i);
        if (end < 0) return true;
        i = end;
        prevSig = 'x';
        continue;
      }
      if (c == '(') return true;
      if (c == '=' && i + 1 < s.length && s[i + 1] == '>') return true;
      if (c != ' ' && c != '\t' && c != '\r' && c != '\n') prevSig = c;
      i++;
    }
    return false;
  }

  /// 主扫描：只认深度 0 处的声明，其余成段跳过。
  List<_HaikuoScopeDecl> scan() {
    final out = <_HaikuoScopeDecl>[];
    var depth = 0;
    while (!_eof) {
      _skipTrivia();
      if (_eof) break;
      final c = _ch();
      if (c == "'" || c == '"') {
        _skipString();
        continue;
      }
      if (c == '`') {
        _skipTemplate();
        continue;
      }
      if (c == '/' && _looksLikeRegex()) {
        _skipRegex();
        continue;
      }
      if (c == '{') {
        depth++;
        _prevKind = 'punct';
        _prevText = '{';
        _i++;
        continue;
      }
      if (c == '}') {
        if (depth > 0) depth--;
        _prevKind = 'punct';
        _prevText = '}';
        _i++;
        continue;
      }
      if (depth == 0 && _isIdentStart(c)) {
        if (_peekKeyword('async') || _peekKeyword('function')) {
          final decl = _tryFunction();
          if (decl != null) {
            out.add(decl);
            continue;
          }
          // 不成形的 function（如函数表达式）：按普通标识符走。
          _readIdent();
          continue;
        }
        if (_peekKeyword('var') ||
            _peekKeyword('let') ||
            _peekKeyword('const')) {
          out.addAll(_tryVarDecl());
          continue;
        }
        _readIdent();
        continue;
      }
      if (c == '(' || c == '[') {
        _skipBalanced(c, c == '(' ? ')' : ']');
        continue;
      }
      if (_isDigit(c)) {
        while (!_eof && (_isIdentPart(_ch()) || _ch() == '.')) {
          _i++;
        }
        _prevKind = 'number';
        _prevText = '';
        continue;
      }
      _prevKind = 'punct';
      _prevText = c;
      _i++;
    }
    return out;
  }
}

/// 剥规则脚本的 `js:` 前缀（脚本字段以 `js:` 开头是海阔的
/// JS 形态标记）；不是 JS 形态（选择器链等）原样返回，由
/// 能力探针/调用方判定。
String stripHaikuoJsPrefix(String script) {
  var text = script.trim();
  if (text.startsWith('js:')) text = text.substring(3).trimLeft();
  return text;
}

/// 是不是 JS 形态脚本：以 `js:` 开头，或明显是 JS 代码
/// （含 setResult/fetch/var 等关键字）。空串回 false。
bool haikuoIsJsScript(String script) {
  final text = script.trim();
  if (text.isEmpty) return false;
  if (text.startsWith('js:')) return true;
  return RegExp(
    r'\b(setResult|setHomeResult|fetch|var |let |const |function|eval|require)\b',
  ).hasMatch(text);
}
