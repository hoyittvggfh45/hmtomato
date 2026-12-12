/// Telegram MTProto 最小客户端（纯 Dart 自写，2026-12-12 用户令
/// 「接」TG 网盘）。
///
/// 参考路子：caamer20/Telegram-Drive（MIT）证明收藏夹/频道可当
/// 网盘文件夹、MTProto 直连无中间服务器；本文件只取协议行为
/// 参考，代码自写，不搬其成品。协议事实按 Telegram 官方
/// MTProto 文档与 layer 167 TL schema 实现子集：
/// - abridged TCP 传输 + auth_key 创建（req_pq_multi →
///   req_DH_params RSA_PAD → set_client_DH_params）；
/// - MTProto 2.0 加密消息（msg_key/AES-IGE，x=0/8 两向）；
/// - invokeWithLayer + initConnection 首包；
/// - 只实现网盘需要的 API：auth.sendCode/signIn/checkPassword
///   （含两步验证 SRP）、export/importAuthorization（跨 DC）、
///   messages.getDialogs/getHistory/searchGlobal/getMessages、
///   channels.getMessages、upload.getFile、account.getPassword。
///
/// 诚实边界：沙箱禁直连 TCP，MTProto 真连未验（协议层单测
/// 覆盖 TL 编解码、AES-IGE、msg_key 派生、RSA_PAD 构造、
/// pq 分解、SRP 计算、Range 分片）；CDN 重定向文件
/// （upload.fileCdnRedirect）暂不支持、如实报错。
/// api_id/api_hash 不内置，用户在登录弹窗自填（my.telegram.org
/// 申请），凭证只存本机（CloudCredentialStore 混淆存储）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart' as pc;

/// MTProto 层错误（rpc_error 原样带 code/text，调用方映射人话）。
class TelegramRpcException implements Exception {
  TelegramRpcException(this.code, this.text);
  final int code;
  final String text;
  @override
  String toString() => 'Telegram 错误 $code：$text';
}

/// 协议/连接层错误（非 rpc_error）。
class TelegramProtocolException implements Exception {
  TelegramProtocolException(this.message);
  final String message;
  @override
  String toString() => message;
}

// ---------------------------------------------------------------------------
// TL 基础编解码
// ---------------------------------------------------------------------------

class TlWriter {
  final BytesBuilder _out = BytesBuilder();

  void raw(List<int> bytes) => _out.add(bytes);

  void int32(int value) {
    final data = ByteData(4)..setInt32(0, value, Endian.little);
    _out.add(data.buffer.asUint8List());
  }

  void uint32(int value) {
    final data = ByteData(4)..setUint32(0, value & 0xffffffff, Endian.little);
    _out.add(data.buffer.asUint8List());
  }

  /// TL long：Dart int 即 64 位，位模式原样小端写出。
  void int64(int value) {
    final data = ByteData(8)..setInt64(0, value, Endian.little);
    _out.add(data.buffer.asUint8List());
  }

  void double64(double value) {
    final data = ByteData(8)..setFloat64(0, value, Endian.little);
    _out.add(data.buffer.asUint8List());
  }

  void bytes(List<int> value) {
    if (value.length <= 253) {
      _out.addByte(value.length);
    } else {
      _out.addByte(254);
      _out.add([
        value.length & 0xff,
        (value.length >> 8) & 0xff,
        (value.length >> 16) & 0xff,
      ]);
    }
    _out.add(value);
    final total = (value.length <= 253 ? 1 : 4) + value.length;
    final pad = (-total) % 4;
    if (pad > 0) _out.add(List.filled(pad, 0));
  }

  void string(String value) => bytes(utf8.encode(value));

  void boolean(bool value) => uint32(value ? 0x997275b5 : 0xbc799737);

  /// `Vector<long>` / `Vector<int>` 头（元素随后逐个写）。
  void vectorHeader(int count) {
    uint32(0x1cb5c415);
    int32(count);
  }

  Uint8List build() => _out.toBytes();
}

class TlReader {
  TlReader(this.data, [this.offset = 0]);
  final Uint8List data;
  int offset;

  int get remaining => data.length - offset;
  bool get atEnd => remaining <= 0;

  Uint8List take(int count) {
    if (count < 0 || offset + count > data.length) {
      throw TelegramProtocolException('TL 数据截断（要 $count 字节）');
    }
    final out = Uint8List.sublistView(data, offset, offset + count);
    offset += count;
    return out;
  }

  int int32() {
    final bytes = take(4);
    return ByteData.sublistView(bytes).getInt32(0, Endian.little);
  }

  int uint32() {
    final bytes = take(4);
    return ByteData.sublistView(bytes).getUint32(0, Endian.little);
  }

  int int64() {
    final bytes = take(8);
    return ByteData.sublistView(bytes).getInt64(0, Endian.little);
  }

  double double64() {
    final bytes = take(8);
    return ByteData.sublistView(bytes).getFloat64(0, Endian.little);
  }

  Uint8List bytes() {
    final first = take(1)[0];
    int length;
    int header;
    if (first <= 253) {
      length = first;
      header = 1;
    } else if (first == 254) {
      final lenBytes = take(3);
      length = lenBytes[0] | (lenBytes[1] << 8) | (lenBytes[2] << 16);
      header = 4;
    } else {
      throw TelegramProtocolException('TL bytes 头非法：$first');
    }
    final value = Uint8List.fromList(take(length));
    final pad = (-(header + length)) % 4;
    if (pad > 0) take(pad);
    return value;
  }

  String string() => utf8.decode(bytes(), allowMalformed: true);

  bool boolean() {
    final id = uint32();
    if (id == 0x997275b5) return true;
    if (id == 0xbc799737) return false;
    throw TelegramProtocolException('TL Bool 构造子非法：${id.toRadixString(16)}');
  }
}

/// 解析出的 TL 对象：构造子 id + 字段表（值类型 int/double/
/// String/Uint8List/bool/List/TlObject）。
class TlObject {
  TlObject(this.id, this.fields);
  final int id;
  final Map<String, Object?> fields;

  Object? operator [](String name) => fields[name];
  int intOf(String name, [int fallback = 0]) =>
      (fields[name] as num?)?.toInt() ?? fallback;
  String stringOf(String name, [String fallback = '']) =>
      fields[name] as String? ?? fallback;
  Uint8List? bytesOf(String name) => fields[name] as Uint8List?;
  TlObject? objectOf(String name) => fields[name] as TlObject?;
  List<Object?> listOf(String name) =>
      (fields[name] as List?)?.cast<Object?>() ?? const [];
  List<TlObject> objectsOf(String name) => [
    for (final item in listOf(name))
      if (item is TlObject) item,
  ];
  bool flag(int bit) => (intOf('flags') & (1 << bit)) != 0;
  bool flag2(int bit) => (intOf('flags2') & (1 << bit)) != 0;
}

/// 构造子 schema：id → 字段规格串（空格分隔 `名:类型`，条件字段
/// `名:flags.N?类型` / `名:flags2.N?类型`，flags 本身写 `flags:#`）。
/// 只登记网盘链路会遇到的构造子（layer 167）；未登记的构造子
/// 解析时抛错，容器内单条失败不连坐（见 _parseContainer）。
const telegramTlSchema = <int, String>{
  0xbc799737: '', // boolFalse
  0x997275b5: '', // boolTrue
  0x3fedd339: '', // true
  0xc4b9f9bb: 'code:int text:string', // error
  0x56730bcc: '', // null
  // Peer / InputPeer
  0x59511722: 'user_id:long', // peerUser
  0x36c6019a: 'chat_id:long', // peerChat
  0xa2a5371e: 'channel_id:long', // peerChannel
  0x7f3b18ea: '', // inputPeerEmpty
  0x7da07ec9: '', // inputPeerSelf
  0x35a95cb9: 'chat_id:long', // inputPeerChat
  0xdde8a54c: 'user_id:long access_hash:long', // inputPeerUser
  0x27bcbbfc: 'channel_id:long access_hash:long', // inputPeerChannel
  0xf35aec28: 'channel_id:long access_hash:long', // inputChannel
  0xee8c1e86: '', // inputChannelEmpty
  // User
  0xd3bc4b7a: 'id:long', // userEmpty
  0x215c4438:
      'flags:# flags2:# id:long access_hash:flags.0?long '
      'first_name:flags.1?string last_name:flags.2?string '
      'username:flags.3?string phone:flags.4?string '
      'photo:flags.5?object status:flags.6?object '
      'bot_info_version:flags.14?int '
      'restriction_reason:flags.18?vector<object> '
      'bot_inline_placeholder:flags.19?string '
      'lang_code:flags.22?string emoji_status:flags.30?object '
      'usernames:flags2.0?vector<object> stories_max_id:flags2.5?int '
      'color:flags2.8?object profile_color:flags2.9?object', // user
  0x4f11bae1: '', // userProfilePhotoEmpty
  0x82d1f706: 'flags:# photo_id:long stripped_thumb:flags.1?bytes dc_id:int',
  0x09d05049: '', // userStatusEmpty
  0xedb93949: 'expires:int', // userStatusOnline
  0x8c703f: 'was_online:int', // userStatusOffline
  0xe26f42f1: '', // userStatusRecently
  0x7bf09fc: '', // userStatusLastWeek
  0x77ebc742: '', // userStatusLastMonth
  0xb4073647: 'flags:# username:string', // username
  0xd072acb4: 'platform:string reason:string text:string',
  0x2de11aae: '', // emojiStatusEmpty
  0x7184603b: 'flags:# document_id:long until:flags.0?int', // emojiStatus
  0xb54b5ac8: 'flags:# color:flags.0?int background_emoji_id:flags.1?long',
  // NotificationSound / PeerNotifySettings
  0x97e8bebe: '',
  0x6f0c34df: '',
  0x830b9ae4: 'title:string data:string',
  0xff6c8049: 'id:long',
  0x99622c0c:
      'flags:# show_previews:flags.0?bool silent:flags.1?bool '
      'mute_until:flags.2?int ios_sound:flags.3?object '
      'android_sound:flags.4?object other_sound:flags.5?object '
      'stories_muted:flags.6?bool stories_hide_sender:flags.7?bool '
      'stories_ios_sound:flags.8?object '
      'stories_android_sound:flags.9?object '
      'stories_other_sound:flags.10?object', // peerNotifySettings
  // Chat
  0x29562865: 'id:long', // chatEmpty
  0x41cbf256:
      'flags:# id:long title:string photo:object '
      'participants_count:int date:int version:int '
      'migrated_to:flags.6?object admin_rights:flags.14?object '
      'default_banned_rights:flags.18?object', // chat
  0x6592a1a7: 'id:long title:string', // chatForbidden
  0x8e87ccd8:
      'flags:# flags2:# id:long access_hash:flags.13?long title:string '
      'username:flags.6?string photo:object date:int '
      'restriction_reason:flags.9?vector<object> '
      'admin_rights:flags.14?object banned_rights:flags.15?object '
      'default_banned_rights:flags.18?object '
      'participants_count:flags.17?int usernames:flags2.0?vector<object> '
      'stories_max_id:flags2.4?int color:flags2.7?object', // channel
  0x17d493d5:
      'flags:# id:long access_hash:long title:string '
      'until_date:flags.16?int', // channelForbidden
  0x37c1011c: '', // chatPhotoEmpty
  0x1c6e1c11: 'flags:# photo_id:long stripped_thumb:flags.1?bytes dc_id:int',
  0x5fb224d5: 'flags:#', // chatAdminRights
  0x9f120418: 'flags:# until_date:int', // chatBannedRights
  // Dialog / Draft
  0xd58a08c6:
      'flags:# peer:object top_message:int read_inbox_max_id:int '
      'read_outbox_max_id:int unread_count:int unread_mentions_count:int '
      'unread_reactions_count:int notify_settings:object '
      'pts:flags.0?int draft:flags.1?object folder_id:flags.4?int '
      'ttl_period:flags.5?int', // dialog
  0x1b0c841a: 'flags:# date:flags.0?int', // draftMessageEmpty
  0x3fccf7ef:
      'flags:# reply_to:flags.4?object message:string '
      'entities:flags.3?vector<object> media:flags.5?object date:int',
  0x22c0f6d5:
      'flags:# reply_to_msg_id:int top_msg_id:flags.0?int '
      'reply_to_peer_id:flags.1?object quote_text:flags.2?string '
      'quote_entities:flags.3?vector<object> quote_offset:flags.4?int',
  0x0e5af939: 'peer:object story_id:int', // inputReplyToStory
  // Message
  0x90a6ca84: 'flags:# id:int peer_id:flags.0?object', // messageEmpty
  0x38116ee0:
      'flags:# id:int from_id:flags.8?object peer_id:object '
      'fwd_from:flags.2?object via_bot_id:flags.11?long '
      'reply_to:flags.3?object date:int message:string '
      'media:flags.9?object reply_markup:flags.6?object '
      'entities:flags.7?vector<object> views:flags.10?int '
      'forwards:flags.10?int replies:flags.23?object '
      'edit_date:flags.15?int post_author:flags.16?string '
      'grouped_id:flags.17?long reactions:flags.20?object '
      'restriction_reason:flags.22?vector<object> '
      'ttl_period:flags.25?int', // message
  0x2b085862:
      'flags:# id:int from_id:flags.8?object peer_id:object '
      'reply_to:flags.3?object date:int action:object '
      'ttl_period:flags.25?int', // messageService
  0x5f777dce:
      'flags:# from_id:flags.0?object from_name:flags.5?string date:int '
      'channel_post:flags.2?int post_author:flags.3?string '
      'saved_from_peer:flags.4?object saved_from_msg_id:flags.4?int '
      'psa_type:flags.6?string', // messageFwdHeader
  0xafbc09db:
      'flags:# reply_to_msg_id:flags.4?int reply_to_peer_id:flags.0?object '
      'reply_from:flags.5?object reply_media:flags.8?object '
      'reply_to_top_id:flags.1?int quote_text:flags.6?string '
      'quote_entities:flags.7?vector<object> quote_offset:flags.10?int',
  0x83d60fc2:
      'flags:# replies:int replies_pts:int '
      'recent_repliers:flags.1?vector<object> '
      'channel_id:flags.2?long max_id:flags.3?int '
      'read_max_id:flags.4?int', // messageReplies
  0x4f2b9479:
      'flags:# results:vector<object> '
      'recent_reactions:flags.1?vector<object>', // messageReactions
  0xa3d1cb80: 'flags:# chosen_order:flags.0?int reaction:object count:int',
  0x8c79b63c: 'flags:# peer_id:object date:int reaction:object',
  0x79f5d419: '', // reactionEmpty
  0x1b2286b8: 'emoticon:string', // reactionEmoji
  0x8935fc73: 'document_id:long', // reactionCustomEmoji
  0x523da4eb: '', // reactionPaid
  // MessageMedia
  0x3ded6320: '', // messageMediaEmpty
  0x695150d7: 'flags:# photo:flags.0?object ttl_seconds:flags.2?int',
  0x56e0d474: 'geo:object', // messageMediaGeo
  0x70322949:
      'phone_number:string first_name:string last_name:string '
      'vcard:string user_id:long', // messageMediaContact
  0x9f84f49e: '', // messageMediaUnsupported
  0x4cf4d72d:
      'flags:# document:flags.0?object alt_document:flags.5?object '
      'ttl_seconds:flags.2?int', // messageMediaDocument
  0xddf10c3b: 'flags:# webpage:object', // messageMediaWebPage
  0x2ec0533f:
      'geo:object title:string address:string provider:string '
      'venue_id:string venue_type:string', // messageMediaVenue
  0xfdb19008: 'game:object', // messageMediaGame
  0x84551347:
      'flags:# title:string description:string photo:flags.0?object '
      'currency:string total_amount:long start_param:string '
      'extended_media:flags.4?object', // messageMediaInvoice (近似)
  0xb940c666:
      'flags:# geo:object heading:flags.0?int period:int '
      'proximity_notification_radius:flags.3?int', // messageMediaGeoLive
  0x4bd6e798: 'poll:object results:object', // messageMediaPoll
  0x3f7ee58b: 'value:int emoticon:string', // messageMediaDice
  0x1117dd5f: '', // geoPointEmpty
  0xb2a2f663:
      'flags:# long:double lat:double access_hash:long '
      'accuracy_radius:flags.0?int', // geoPoint
  // WebPage
  0x211a1788: 'flags:# id:long url:flags.0?string', // webPageEmpty
  0xb0d13e47: 'flags:# id:long url:flags.0?string date:int',
  0xe89c45b2:
      'flags:# id:long url:string display_url:string hash:int '
      'type:flags.0?string site_name:flags.1?string '
      'title:flags.2?string description:flags.3?string '
      'photo:flags.4?object embed_url:flags.5?string '
      'embed_type:flags.5?string embed_width:flags.6?int '
      'embed_height:flags.6?int duration:flags.7?int '
      'author:flags.8?string document:flags.9?object '
      'cached_page:flags.10?object '
      'attributes:flags.12?vector<object>', // webPage
  0x54b56617:
      'flags:# documents:flags.0?vector<object> '
      'settings:flags.1?object', // webPageAttributeTheme
  0x8294379c:
      'flags:# base_theme:object accent_color:int '
      'message_colors:flags.0?vector<int> '
      'wallpaper:flags.1?object', // themeSettings (近似)
  0x7f891213: 'webpage:object pts:int pts_count:int', // updateWebPage
  // Game / Poll
  0xbdf9653b:
      'flags:# id:long access_hash:long short_name:string title:string '
      'description:string photo:object document:flags.0?object',
  0x86e18161:
      'id:long flags:# question:object answers:vector<object> '
      'close_period:flags.4?int close_date:flags.5?int', // poll
  0x6ca9c2e9: 'text:object option:bytes', // pollAnswer
  0x751f3146: 'text:string entities:vector<object>', // textWithEntities
  0x7ad1fec9:
      'flags:# results:flags.1?vector<object> '
      'total_voters:flags.2?int recent_voters:flags.3?vector<object> '
      'solution:flags.4?string solution_entities:flags.4?vector<object>',
  0x3b6c5609: 'flags:# option:bytes voters:int', // pollAnswerVoters
  // Photo / Document
  0x2331b22d: 'id:long', // photoEmpty
  0xfb197a65:
      'flags:# id:long access_hash:long file_reference:bytes date:int '
      'sizes:vector<object> video_sizes:flags.1?vector<object> '
      'dc_id:int', // photo
  0x0e17e23c: 'type:string', // photoSizeEmpty
  0x75c78e60: 'type:string w:int h:int size:int', // photoSize
  0x021e1ad6: 'type:string w:int h:int bytes:bytes', // photoCachedSize
  0xe0b0bc2e: 'type:string bytes:bytes', // photoStrippedSize
  0xfa3efb95: 'type:string w:int h:int sizes:vector<int>', // progressive
  0xd8214d41: 'type:string bytes:bytes', // photoPathSize
  0xde33b094:
      'flags:# type:string w:int h:int size:int '
      'video_start_ts:flags.0?double', // videoSize
  0x36f8c871: 'id:long', // documentEmpty
  0x8fd4c4d8:
      'flags:# id:long access_hash:long file_reference:bytes date:int '
      'mime_type:string size:long thumbs:flags.0?vector<object> '
      'video_thumbs:flags.1?vector<object> dc_id:int '
      'attributes:vector<object>', // document
  0x6c37c15c: 'w:int h:int', // documentAttributeImageSize
  0x11b58939: '', // documentAttributeAnimated
  0x6319d612:
      'flags:# alt:string stickerset:object '
      'mask_coords:flags.0?object', // documentAttributeSticker
  0xd38ff1c2:
      'flags:# duration:double w:int h:int '
      'preload_prefix_size:flags.2?int', // documentAttributeVideo
  0x9852f9c6:
      'flags:# duration:int title:flags.0?string '
      'performer:flags.1?string waveform:flags.2?bytes',
  0x15590068: 'file_name:string', // documentAttributeFilename
  0x9801d2f7: '', // documentAttributeHasStickers
  0xfd149899: 'flags:# alt:string stickerset:object', // customEmoji
  0xffb62b95: '', // inputStickerSetEmpty
  0x9de7a269: 'id:long access_hash:long', // inputStickerSetID
  0x861cc8a0: 'short_name:string', // inputStickerSetShortName
  0xaed6dbb2: 'n:int x:double y:double zoom:double', // maskCoords
  // MessageEntity（offset/length 为主，个别带附加字段）
  0xbb92ba95: 'offset:int length:int',
  0xfa04579d: 'offset:int length:int',
  0x6f635b0d: 'offset:int length:int',
  0x6ed02538: 'offset:int length:int',
  0x64e475c2: 'offset:int length:int',
  0xbd610bc9: 'offset:int length:int',
  0x826f8b60: 'offset:int length:int',
  0x28a20571: 'offset:int length:int',
  0x73924be0: 'offset:int length:int language:string',
  0x76a6d327: 'offset:int length:int url:string',
  0x352dca58: 'offset:int length:int user_id:long',
  0x208e68c9: 'offset:int length:int user_id:object',
  0x9b69e34b: 'offset:int length:int', // phone
  0x4c4e743f: 'offset:int length:int', // cashtag
  0xbf0693d4: 'offset:int length:int', // underline
  0x9bf8bb95: 'offset:int length:int', // strike
  0x761e6af4: 'offset:int length:int', // blockquote
  0x20df5d0: 'offset:int length:int', // bankCard
  0x32ca960f: 'offset:int length:int', // spoiler
  0xc8cf05f8: 'offset:int length:int document_id:long', // customEmoji
  0x6c7f368e: 'offset:int length:int', // botCommand
  // ReplyMarkup / KeyboardButton
  0xa85dd8c1: 'flags:# rows:vector<object>', // replyKeyboardMarkup 近似
  0x85dd99d1: 'flags:# rows:vector<object> placeholder:flags.3?string',
  0x48a30254: 'rows:vector<object>', // replyInlineMarkup
  0xa03e5b85: 'flags:#', // replyKeyboardHide
  0x86b40b08: 'flags:# placeholder:flags.3?string', // forceReply
  0x77608b83: 'buttons:vector<object>', // keyboardButtonRow
  0xa2fa4880: 'text:string',
  0x258aff05: 'text:string url:string',
  0x35bbdb6b: 'flags:# text:string data:bytes',
  0xb16a6c29: 'text:string',
  0xfc796b3f: 'text:string',
  0x93b9fbb5:
      'flags:# text:string query:string '
      'peer_types:flags.1?vector<object>',
  0x50f41ccf: 'text:string',
  0xafd93fbb: 'text:string',
  0xdbb9886:
      'flags:# text:string fwd_text:flags.0?string url:string button_id:int',
  0xbbc7515d: 'flags:# text:string',
  0x308660c1: 'text:string user_id:object',
  0x13767230: 'text:string url:string',
  0x75d3fb85: 'text:string url:string',
  0x53e7b570:
      'flags:# text:string button_id:int peer_type:object '
      'max_quantity:int',
  0x75c48c8e: 'text:string copy_text:string',
  // MessageAction（常见）
  0xb6aef7b0: '',
  0xbd47cbad: 'title:string users:vector<long>',
  0xb5a1ce5a: 'title:string',
  0x7fcb13a8: 'photo:object',
  0x95e3fbef: '',
  0x15cefd00: 'users:vector<long>',
  0xa43f30cc: 'user_id:long',
  0x95d2ac92: 'title:string', // channelCreate
  0x94bd38ed: '', // pinMessage
  0xa2875319: 'chat_id:long', // migrateChat action? chatMigrateTo
  0x51bdb021: 'title:string chat_id:long',
  // auth
  0x5e002502:
      'flags:# type:object phone_code_hash:string '
      'next_type:flags.1?object timeout:flags.2?int', // auth.sentCode
  0x2390fe44: 'authorization:object', // auth.sentCodeSuccess
  0x3dbb5986: 'length:int', // sentCodeTypeApp
  0xc000bba2: 'length:int', // sentCodeTypeSms
  0x5353e5a7: 'length:int', // sentCodeTypeCall
  0xab03c6d9: 'pattern:string', // sentCodeTypeFlashCall
  0x82006484: 'prefix:string length:int', // sentCodeTypeMissedCall
  0xf450f59b: 'flags:# email_pattern:string length:int', // emailCode
  0xa5491dea: 'flags:#', // setUpEmailRequired
  0xd9565c39: 'url:string length:int', // fragmentSms
  0x72a3158c: '', // codeTypeSms
  0x741cd3e3: '', // codeTypeCall
  0x226ccefb: '', // codeTypeFlashCall
  0x2ea2c0d4:
      'flags:# otherwise_relogin_days:flags.1?int '
      'tmp_sessions:flags.0?int future_auth_token:flags.2?bytes '
      'user:object', // auth.authorization
  0x44747e9a: 'flags:# terms_of_service:flags.0?object',
  0x780a0310:
      'flags:# id:object text:string entities:vector<object> '
      'min_age_confirm:flags.1?int', // help.termsOfService
  0x7d748d04: 'data:string', // dataJSON
  0xb434e2b8: 'id:long bytes:bytes', // auth.exportedAuthorization
  // account.password / SRP
  0x957b50fb:
      'flags:# current_algo:flags.2?object srp_B:flags.2?bytes '
      'srp_id:flags.2?long hint:flags.3?string '
      'email_unconfirmed_pattern:flags.4?string new_algo:object '
      'new_secure_algo:object secure_random:bytes '
      'pending_reset_date:flags.5?int '
      'login_email_pattern:flags.6?string', // account.password
  0xd45ab096: '', // passwordKdfAlgoUnknown
  0x3a912d4a: 'salt1:bytes salt2:bytes g:int p:bytes',
  0x004a8537: '', // securePasswordKdfAlgoUnknown
  0xbbf2dda0: 'salt:bytes',
  0x86471d92: 'salt:bytes',
  // messages.*
  0x15ba6c40:
      'dialogs:vector<object> messages:vector<object> '
      'chats:vector<object> users:vector<object>', // messages.dialogs
  0x71e094f3:
      'count:int dialogs:vector<object> messages:vector<object> '
      'chats:vector<object> users:vector<object>', // dialogsSlice
  0xf0e3e596: 'count:int', // dialogsNotModified
  0x8c718e87:
      'messages:vector<object> chats:vector<object> '
      'users:vector<object>', // messages.messages
  0x3a54685e:
      'flags:# count:int next_rate:flags.0?int '
      'offset_id_offset:flags.2?int messages:vector<object> '
      'chats:vector<object> users:vector<object>', // messagesSlice
  0xc776ba4e:
      'flags:# pts:int count:int offset_id_offset:flags.2?int '
      'messages:vector<object> topics:vector<object> '
      'chats:vector<object> users:vector<object>', // channelMessages
  0x74535f21: 'count:int', // messagesNotModified
  0x023f109b: 'id:int', // forumTopicDeleted
  0x71701da9:
      'flags:# id:int date:int title:string icon_color:int '
      'icon_emoji_id:flags.0?long top_message:int '
      'read_inbox_max_id:int read_outbox_max_id:int unread_count:int '
      'unread_mentions_count:int unread_reactions_count:int '
      'from_id:object notify_settings:object draft:flags.4?object',
  // upload.*
  0x096a18d5: 'type:object mtime:int bytes:bytes', // upload.file
  0xf18cda44:
      'dc_id:int file_token:bytes encryption_key:bytes '
      'encryption_iv:bytes file_hashes:vector<object>',
  0x6242c773: 'offset:long limit:int hash:bytes', // fileHash
  0xaa963b05: '',
  0x40bc6f52: '',
  0x007efe0e: '',
  0xcae1aadf: '',
  0x0a4f63c0: '',
  0xae1e508d: '',
  0x528a0677: '',
  0x4b09ebbc: '',
  0xb3cea0e4: '',
  0x1081464c: '',
  // MTProto service
  0x2144ca19: 'error_code:int error_message:string', // rpc_error
  0x5e2ad36e: '', // rpc_answer_unknown
  0xcd78e586: '', // rpc_answer_dropped_running
  0xa43ad8b7: 'msg_id:long seq_no:int bytes:int', // rpc_answer_dropped
  0x62d6b459: 'msg_ids:vector<long>', // msgs_ack
  0x347773c5: 'msg_id:long ping_id:long', // pong
  0xa7eff811: 'bad_msg_id:long bad_msg_seqno:int error_code:int',
  0xedab447b:
      'bad_msg_id:long bad_msg_seqno:int error_code:int '
      'new_server_salt:long', // bad_server_salt
  0x9ec20908: 'first_msg_id:long unique_id:long server_salt:long',
  0x276d3ec6: 'msg_id:long answer_msg_id:long bytes:int status:int',
  0x809db6df: 'answer_msg_id:long bytes:int status:int',
  0xae500895: 'req_msg_id:long now:int salts:vector<object>',
  0x0949d9dc: 'valid_since:int valid_until:int salt:long',
  0x3072cfa1: 'packed_data:bytes', // gzip_packed
  // updates（只登记外壳，内层 update 未知时容器单条容错）
  0xe317af7e: '', // updatesTooLong
  0x74ae4240:
      'updates:vector<object> users:vector<object> '
      'chats:vector<object> date:int seq:int', // updates
  0x725b04c3:
      'updates:vector<object> users:vector<object> '
      'chats:vector<object> date:int seq_start:int seq:int',
  0x78d4dec1: 'update:object date:int', // updateShort
  // auth_key 创建（明文阶段）
  0x05162463:
      'nonce:int128 server_nonce:int128 pq:bytes '
      'fingerprints:vector<long>', // resPQ
  0xd0e8075c: 'nonce:int128 server_nonce:int128 encrypted_answer:bytes',
  0x79cb045d: 'nonce:int128 server_nonce:int128 new_nonce_hash:int128',
  0xb5890dba:
      'nonce:int128 server_nonce:int128 g:int dh_prime:bytes '
      'g_a:bytes server_time:int', // server_DH_inner_data
  0x3bcbf734: 'nonce:int128 server_nonce:int128 new_nonce_hash1:int128',
  0x46dc1fb9: 'nonce:int128 server_nonce:int128 new_nonce_hash2:int128',
  0xa69dae02: 'nonce:int128 server_nonce:int128 new_nonce_hash3:int128',
};

/// 按 schema 解析一个 TL 对象（构造子 id 在流里）。
TlObject telegramParseObject(TlReader reader) {
  final id = reader.uint32();
  return telegramParseObjectBody(reader, id);
}

TlObject telegramParseObjectBody(TlReader reader, int id) {
  if (id == 0x1cb5c415) {
    throw TelegramProtocolException('裸 Vector 不能当对象解析');
  }
  final spec = telegramTlSchema[id];
  if (spec == null) {
    throw TelegramProtocolException(
      '未登记的 TL 构造子 ${id.toRadixString(16).padLeft(8, '0')}'
      '（layer 167 子集外）',
    );
  }
  final fields = <String, Object?>{};
  if (spec.isEmpty) return TlObject(id, fields);
  var flags = 0;
  var flags2 = 0;
  for (final part in spec.split(' ')) {
    if (part.isEmpty) continue;
    final colon = part.indexOf(':');
    final name = part.substring(0, colon);
    var type = part.substring(colon + 1);
    if (type == '#') {
      final value = reader.int32();
      fields[name] = value;
      if (name == 'flags') flags = value;
      if (name == 'flags2') flags2 = value;
      continue;
    }
    final cond = RegExp(r'^(flags2?)\.(\d+)\?(.+)$').firstMatch(type);
    if (cond != null) {
      final bits = cond.group(1) == 'flags' ? flags : flags2;
      final bit = int.parse(cond.group(2)!);
      type = cond.group(3)!;
      if ((bits & (1 << bit)) == 0) continue;
      if (type == 'true') {
        fields[name] = true;
        continue;
      }
    }
    fields[name] = _readTlValue(reader, type);
  }
  return TlObject(id, fields);
}

Object? _readTlValue(TlReader reader, String type) {
  switch (type) {
    case 'int':
      return reader.int32();
    case 'long':
      return reader.int64();
    case 'double':
      return reader.double64();
    case 'string':
      return reader.string();
    case 'bytes':
      return reader.bytes();
    case 'bool':
      return reader.boolean();
    case 'true':
      return true;
    case 'object':
      return telegramParseObject(reader);
    case 'int128':
      return Uint8List.fromList(reader.take(16));
    case 'int256':
      return Uint8List.fromList(reader.take(32));
    default:
      final vector = RegExp(r'^vector<(.+)>$').firstMatch(type);
      if (vector != null) {
        final ctor = reader.uint32();
        if (ctor != 0x1cb5c415) {
          throw TelegramProtocolException(
            'Vector 构造子非法：${ctor.toRadixString(16)}',
          );
        }
        final count = reader.int32();
        if (count < 0 || count > 100000) {
          throw TelegramProtocolException('Vector 长度非法：$count');
        }
        final inner = vector.group(1)!;
        return [for (var i = 0; i < count; i++) _readTlValue(reader, inner)];
      }
      throw TelegramProtocolException('未知 TL 类型：$type');
  }
}

// ---------------------------------------------------------------------------
// 加密原语：AES-IGE / msg_key 派生 / RSA_PAD / pq 分解 / SRP
// ---------------------------------------------------------------------------

Uint8List _sha1(List<int> data) => Uint8List.fromList(sha1.convert(data).bytes);
Uint8List _sha256(List<int> data) =>
    Uint8List.fromList(sha256.convert(data).bytes);

Uint8List _xor(List<int> a, List<int> b) =>
    Uint8List.fromList([for (var i = 0; i < a.length; i++) a[i] ^ b[i]]);

/// AES-256-IGE 加/解密（data 长度须为 16 的倍数，iv 32 字节）。
Uint8List telegramAesIge(
  Uint8List data,
  Uint8List key,
  Uint8List iv, {
  required bool encrypt,
}) {
  if (data.length % 16 != 0) {
    throw ArgumentError('IGE 数据长度须为 16 的倍数');
  }
  final cipher = pc.AESEngine()..init(encrypt, pc.KeyParameter(key));
  final out = Uint8List(data.length);
  var prevCipher = Uint8List.sublistView(iv, 0, 16);
  var prevPlain = Uint8List.sublistView(iv, 16, 32);
  final block = Uint8List(16);
  for (var offset = 0; offset < data.length; offset += 16) {
    final chunk = Uint8List.sublistView(data, offset, offset + 16);
    if (encrypt) {
      for (var i = 0; i < 16; i++) {
        block[i] = chunk[i] ^ prevCipher[i];
      }
      final encrypted = Uint8List(16);
      cipher.processBlock(block, 0, encrypted, 0);
      for (var i = 0; i < 16; i++) {
        out[offset + i] = encrypted[i] ^ prevPlain[i];
      }
      prevCipher = Uint8List.sublistView(out, offset, offset + 16);
      prevPlain = chunk;
    } else {
      for (var i = 0; i < 16; i++) {
        block[i] = chunk[i] ^ prevPlain[i];
      }
      final decrypted = Uint8List(16);
      cipher.processBlock(block, 0, decrypted, 0);
      for (var i = 0; i < 16; i++) {
        out[offset + i] = decrypted[i] ^ prevCipher[i];
      }
      prevPlain = Uint8List.sublistView(out, offset, offset + 16);
      prevCipher = chunk;
    }
  }
  return out;
}

/// MTProto 2.0 msg_key：substr(SHA256(auth_key[88+x..+32] + 明文),8,16)。
/// x=0 客户端→服务器，x=8 服务器→客户端。
Uint8List telegramMsgKey(Uint8List authKey, Uint8List plaintext, int x) {
  final hash = _sha256([
    ...Uint8List.sublistView(authKey, 88 + x, 88 + x + 32),
    ...plaintext,
  ]);
  return Uint8List.sublistView(hash, 8, 24);
}

/// 由 msg_key + auth_key 派生 AES key/iv（MTProto 2.0 公式）。
({Uint8List key, Uint8List iv}) telegramAesKeyIv(
  Uint8List authKey,
  Uint8List msgKey,
  int x,
) {
  final a = _sha256([...msgKey, ...Uint8List.sublistView(authKey, x, x + 36)]);
  final b = _sha256([
    ...Uint8List.sublistView(authKey, 40 + x, 40 + x + 36),
    ...msgKey,
  ]);
  final key = Uint8List.fromList([
    ...Uint8List.sublistView(a, 0, 8),
    ...Uint8List.sublistView(b, 8, 24),
    ...Uint8List.sublistView(a, 24, 32),
  ]);
  final iv = Uint8List.fromList([
    ...Uint8List.sublistView(b, 0, 8),
    ...Uint8List.sublistView(a, 8, 24),
    ...Uint8List.sublistView(b, 24, 32),
  ]);
  return (key: key, iv: iv);
}

BigInt _bytesToBigInt(List<int> bytes) {
  var value = BigInt.zero;
  for (final byte in bytes) {
    value = (value << 8) | BigInt.from(byte);
  }
  return value;
}

Uint8List _bigIntToBytes(BigInt value, int length) {
  final out = Uint8List(length);
  var rest = value;
  for (var i = length - 1; i >= 0; i--) {
    out[i] = (rest & BigInt.from(0xff)).toInt();
    rest >>= 8;
  }
  return out;
}

/// Telegram 服务器 RSA 公钥（指纹 c3b42b026ce86b21，e=65537；
/// 指纹 = TL(n)+TL(e) 的 SHA1 尾 8 字节小端，单测钉死核对）。
const telegramServerRsaFingerprint = 0xc3b42b026ce86b21;
const telegramServerRsaModulusHex =
    'c150023e2f70db7985ded064759cfecf0af328e69a41daf4d6f01b538135a6f'
    '91f8f8b2a0ec9ba9720ce352efcf6c5680ffc424bd634864902de0b4bd6d49f'
    '4e580230e3ae97d95c8b19442b3c0a10d8f5633fecedd6926a7f6dab0ddb7d4'
    '57f9ea81b8465fcd6fffeed114011df91c059caedaf97625f6c96ecc7472555'
    '6934ef781d866b34f011fce4d835a090196e9a5f0e4449af7eb697ddb907649'
    '4ca5f81104a305b6dd27665722c46b60e5df680fb16b210607ef217652e6023'
    '6c255f6a28315f4083a96791d7214bf64c1df4fd0db1944fb26a2a57031b32e'
    'ee64ad15a8ba68885cde74a5bfc920f6abf59ba5c75506373e7130f9042da922'
    '179251f';

Uint8List _hexToBytes(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

/// RSA_PAD 构造（auth_key 创建用）：data 补随机到 192 字节 →
/// 反转 → 拼 SHA256(temp_key+data_with_padding) → AES-IGE
/// （temp_key，iv=0）→ temp_key 与密文哈希异或拼头 → RSA 公钥
/// 加密出 256 字节。随机源可注入（单测确定性）。
Uint8List telegramRsaPad(Uint8List data, {Random? random, Uint8List? modulus}) {
  final rng = random ?? Random.secure();
  if (data.length > 192) {
    throw ArgumentError('RSA_PAD 数据过长：${data.length}');
  }
  final padded = Uint8List(192);
  padded.setRange(0, data.length, data);
  for (var i = data.length; i < 192; i++) {
    padded[i] = rng.nextInt(256);
  }
  final reversed = Uint8List.fromList(padded.reversed.toList());
  final tempKey = Uint8List.fromList(
    List.generate(32, (_) => rng.nextInt(256)),
  );
  final dataWithHash = Uint8List.fromList([
    ...reversed,
    ..._sha256([...tempKey, ...padded]),
  ]);
  final encrypted = telegramAesIge(
    dataWithHash,
    tempKey,
    Uint8List(32),
    encrypt: true,
  );
  final tempKeyXor = _xor(tempKey, _sha256(encrypted));
  final keyAesEncrypted = Uint8List.fromList([...tempKeyXor, ...encrypted]);
  final n = _bytesToBigInt(modulus ?? _hexToBytes(telegramServerRsaModulusHex));
  final cipher = _bytesToBigInt(keyAesEncrypted).modPow(BigInt.from(65537), n);
  return _bigIntToBytes(cipher, 256);
}

/// pq 分解（Pollard rho）：pq 为两个素数之积，返回 (p, q) 且 p<q。
(BigInt, BigInt) telegramFactorizePq(BigInt pq) {
  if (pq <= BigInt.one) throw ArgumentError('pq 非法');
  if (pq.isEven) return (BigInt.two, pq ~/ BigInt.two);
  final rng = Random(0x5eed);
  BigInt randomBelow(BigInt bound) {
    final bits = bound.bitLength;
    var value = BigInt.zero;
    var produced = 0;
    while (produced < bits) {
      value = (value << 30) | BigInt.from(rng.nextInt(1 << 30));
      produced += 30;
    }
    return value % bound;
  }

  while (true) {
    var x = randomBelow(pq);
    final c = randomBelow(pq);
    var y = x;
    var d = BigInt.one;
    BigInt f(BigInt v) => (v * v + c) % pq;
    var guard = 0;
    while (d == BigInt.one && guard++ < 200000) {
      x = f(x);
      y = f(f(y));
      d = (x - y).abs().gcd(pq);
    }
    if (d != BigInt.one && d != pq) {
      final other = pq ~/ d;
      return d < other ? (d, other) : (other, d);
    }
  }
}

/// 两步验证 SRP（account.getPassword 的 current_algo + srp_B）：
/// 返回 (A, M1) 两段 256 字节。随机 a 可注入（单测）。
({Uint8List a, Uint8List m1}) telegramSrpProof({
  required String password,
  required Uint8List salt1,
  required Uint8List salt2,
  required int g,
  required Uint8List pBytes,
  required Uint8List srpB,
  Random? random,
}) {
  final p = _bytesToBigInt(pBytes);
  final bValue = _bytesToBigInt(srpB);
  Uint8List h(List<int> data) => _sha256(data);
  final hash1 = h([...salt1, ...utf8.encode(password), ...salt1]);
  final hash2 = h([...salt2, ...hash1, ...salt2]);
  final hash3 = _pbkdf2HmacSha512(hash2, salt1, 100000, 64);
  final x = _bytesToBigInt(h([...salt2, ...hash3, ...salt2]));
  final gBig = BigInt.from(g);
  final v = gBig.modPow(x, p);
  final k = _bytesToBigInt(
    h([..._bigIntToBytes(p, 256), ..._bigIntToBytes(gBig, 256)]),
  );
  final rng = random ?? Random.secure();
  final aSecret = _bytesToBigInt(
    Uint8List.fromList(List.generate(256, (_) => rng.nextInt(256))),
  );
  final aValue = gBig.modPow(aSecret, p);
  final aBytes = _bigIntToBytes(aValue, 256);
  final bBytes = _bigIntToBytes(bValue, 256);
  final u = _bytesToBigInt(h([...aBytes, ...bBytes]));
  var base = (bValue - k * v) % p;
  if (base < BigInt.zero) base += p;
  final s = base.modPow(aSecret + u * x, p);
  final sessionKey = h(_bigIntToBytes(s, 256));
  final hp = h(_bigIntToBytes(p, 256));
  final hg = h(_bigIntToBytes(gBig, 256));
  final m1 = h([
    ..._xor(hp, hg),
    ...h(salt1),
    ...h(salt2),
    ...aBytes,
    ...bBytes,
    ...sessionKey,
  ]);
  return (a: aBytes, m1: m1);
}

Uint8List _pbkdf2HmacSha512(
  List<int> password,
  List<int> salt,
  int iterations,
  int keyLength,
) {
  final hmac = Hmac(sha512, password);
  final out = BytesBuilder();
  var blockIndex = 1;
  while (out.length < keyLength) {
    var u = hmac.convert([
      ...salt,
      (blockIndex >> 24) & 0xff,
      (blockIndex >> 16) & 0xff,
      (blockIndex >> 8) & 0xff,
      blockIndex & 0xff,
    ]).bytes;
    final t = List<int>.of(u);
    for (var i = 1; i < iterations; i++) {
      u = hmac.convert(u).bytes;
      for (var j = 0; j < t.length; j++) {
        t[j] ^= u[j];
      }
    }
    out.add(t);
    blockIndex++;
  }
  return Uint8List.fromList(out.toBytes().sublist(0, keyLength));
}

// ---------------------------------------------------------------------------
// 传输与会话
// ---------------------------------------------------------------------------

/// 生产 DC 地址（官方 config 的常用入口，端口 443）。
const telegramDcAddresses = <int, String>{
  1: '149.154.175.53',
  2: '149.154.167.51',
  3: '149.154.175.100',
  4: '149.154.167.91',
  5: '91.108.56.130',
};

const telegramLayer = 167;

class _PendingRequest {
  _PendingRequest(this.completer);
  final Completer<TlObject> completer;
}

/// 一个 DC 的 MTProto 连接：auth_key 可复用（凭证里存），没有
/// 时现场创建。请求并发按 msg_id 对账，容器/gzip 展开，
/// 服务消息（ack/pong/bad_msg/new_session）内部消化。
class TelegramMtprotoClient {
  TelegramMtprotoClient({
    required this.dcId,
    required this.apiId,
    required this.apiHash,
    Uint8List? authKey,
    int serverSalt = 0,
    Socket? socket,
    // ignore: prefer_initializing_formals
  }) : _authKey = authKey,
       // ignore: prefer_initializing_formals
       _serverSalt = serverSalt,
       // ignore: prefer_initializing_formals
       _socket = socket;

  final int dcId;
  final int apiId;
  final String apiHash;

  Socket? _socket;
  StreamSubscription<Uint8List>? _subscription;
  final BytesBuilder _buffer = BytesBuilder();
  Uint8List? _authKey;
  int _serverSalt;
  int _sessionId = 0;
  int _seqNo = 0;
  int _lastMsgId = 0;
  bool _initialized = false;
  bool _closed = false;
  final Map<int, _PendingRequest> _pending = {};
  final Map<int, Completer<TlObject>> _plainPending = {};
  Timer? _pingTimer;

  Uint8List? get authKey => _authKey;
  int get serverSalt => _serverSalt;
  bool get isConnected => _socket != null && !_closed;

  int get _authKeyId {
    final key = _authKey;
    if (key == null) return 0;
    final hash = _sha1(key);
    return ByteData.sublistView(hash, 12, 20).getInt64(0, Endian.little);
  }

  Future<void> connect({Duration timeout = const Duration(seconds: 20)}) async {
    if (isConnected) return;
    final address = telegramDcAddresses[dcId];
    if (address == null) {
      throw TelegramProtocolException('未知 DC：$dcId');
    }
    _closed = false;
    _sessionId = _randomInt64();
    _seqNo = 0;
    _initialized = false;
    final socket =
        _socket ?? await Socket.connect(address, 443, timeout: timeout);
    _socket = socket;
    socket.setOption(SocketOption.tcpNoDelay, true);
    // abridged 传输头。
    socket.add([0xef]);
    _subscription = socket.listen(
      _onData,
      onError: (Object e) => _failAll('连接错误：$e'),
      onDone: () => _failAll('连接已关闭'),
    );
    if (_authKey == null) {
      await _createAuthKey().timeout(timeout);
    }
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      unawaited(_ping().catchError((_) {}));
    });
  }

  Future<void> close() async {
    _closed = true;
    _pingTimer?.cancel();
    await _subscription?.cancel();
    _socket?.destroy();
    _socket = null;
  }

  void _failAll(String message) {
    if (_closed) return;
    for (final pending in _pending.values) {
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(TelegramProtocolException(message));
      }
    }
    _pending.clear();
    for (final completer in _plainPending.values) {
      if (!completer.isCompleted) {
        completer.completeError(TelegramProtocolException(message));
      }
    }
    _plainPending.clear();
  }

  int _randomInt64() {
    final rng = Random.secure();
    return (rng.nextInt(1 << 31) << 32) | rng.nextInt(1 << 32);
  }

  int _nextMsgId() {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    var msgId = (nowMs ~/ 1000) << 32 | ((nowMs % 1000) << 20);
    msgId &= ~3;
    if (msgId <= _lastMsgId) msgId = _lastMsgId + 4;
    _lastMsgId = msgId;
    return msgId;
  }

  // --- abridged 分帧 -------------------------------------------------------

  void _sendPacket(Uint8List payload) {
    final socket = _socket;
    if (socket == null) throw TelegramProtocolException('未连接');
    final words = payload.length ~/ 4;
    final header = words < 127
        ? Uint8List.fromList([words])
        : Uint8List.fromList([
            0x7f,
            words & 0xff,
            (words >> 8) & 0xff,
            (words >> 16) & 0xff,
          ]);
    socket.add([...header, ...payload]);
  }

  void _onData(Uint8List chunk) {
    _buffer.add(chunk);
    while (true) {
      final data = _buffer.toBytes();
      if (data.isEmpty) return;
      final first = data[0];
      // quick ack：4 字节且最高位置位。
      if (first & 0x80 != 0) {
        if (data.length < 4) return;
        _consume(4);
        continue;
      }
      int headerLength;
      int words;
      if (first == 0x7f) {
        if (data.length < 4) return;
        words = data[1] | (data[2] << 8) | (data[3] << 16);
        headerLength = 4;
      } else {
        words = first;
        headerLength = 1;
      }
      final packetLength = words * 4;
      if (packetLength <= 0 || packetLength > 16 * 1024 * 1024) {
        _failAll('MTProto 包长非法：$packetLength');
        unawaited(close());
        return;
      }
      if (data.length < headerLength + packetLength) return;
      final packet = Uint8List.sublistView(
        data,
        headerLength,
        headerLength + packetLength,
      );
      _consume(headerLength + packetLength);
      try {
        _onPacket(Uint8List.fromList(packet));
      } catch (e) {
        _failAll('MTProto 包解析失败：$e');
      }
    }
  }

  void _consume(int count) {
    final data = _buffer.toBytes();
    _buffer.clear();
    if (count < data.length) {
      _buffer.add(Uint8List.sublistView(data, count));
    }
  }

  void _onPacket(Uint8List packet) {
    if (packet.length < 8) return;
    final authKeyId = ByteData.sublistView(
      packet,
      0,
      8,
    ).getInt64(0, Endian.little);
    if (authKeyId == 0) {
      // 明文包：auth_key_id(8) msg_id(8) length(4) body。
      if (packet.length < 20) return;
      final length = ByteData.sublistView(
        packet,
        16,
        20,
      ).getInt32(0, Endian.little);
      final body = Uint8List.sublistView(packet, 20, 20 + length);
      final object = telegramParseObject(TlReader(body));
      // 明文阶段按到达顺序对账（auth_key 创建是串行流程）。
      if (_plainPending.isNotEmpty) {
        final key = _plainPending.keys.first;
        _plainPending.remove(key)?.complete(object);
      }
      return;
    }
    final authKey = _authKey;
    if (authKey == null) return;
    if (packet.length < 24 + 16) return;
    final msgKey = Uint8List.sublistView(packet, 8, 24);
    final encrypted = Uint8List.sublistView(packet, 24);
    final derived = telegramAesKeyIv(authKey, msgKey, 8);
    final plain = telegramAesIge(
      encrypted,
      derived.key,
      derived.iv,
      encrypt: false,
    );
    // 校验 msg_key（防篡改/串话）。
    final expected = telegramMsgKey(authKey, plain, 8);
    var same = true;
    for (var i = 0; i < 16; i++) {
      if (expected[i] != msgKey[i]) same = false;
    }
    if (!same) {
      _failAll('MTProto msg_key 校验失败');
      return;
    }
    final reader = TlReader(plain);
    reader.take(8); // salt
    reader.take(8); // session_id
    reader.int64(); // msg_id
    reader.int32(); // seq_no
    final length = reader.int32();
    if (length < 0 || reader.offset + length > plain.length) {
      _failAll('MTProto 消息长度非法');
      return;
    }
    final body = Uint8List.sublistView(
      plain,
      reader.offset,
      reader.offset + length,
    );
    _onMessageBody(body);
  }

  void _onMessageBody(Uint8List body) {
    final reader = TlReader(body);
    final ctor = reader.uint32();
    switch (ctor) {
      case 0x73f1f8dc: // msg_container
        final count = reader.int32();
        for (var i = 0; i < count; i++) {
          reader.int64(); // msg_id
          reader.int32(); // seq_no
          final length = reader.int32();
          final inner = reader.take(length);
          try {
            _onMessageBody(Uint8List.fromList(inner));
          } catch (_) {
            // 容器内单条未知构造子（如新 update）不连坐 rpc_result。
          }
        }
      case 0x3072cfa1: // gzip_packed
        final packed = reader.bytes();
        _onMessageBody(Uint8List.fromList(gzip.decode(packed)));
      case 0xf35c6d01: // rpc_result
        final reqMsgId = reader.int64();
        final result = _parseRpcResult(reader);
        final pending = _pending.remove(reqMsgId);
        if (pending == null || pending.completer.isCompleted) return;
        if (result.id == 0x2144ca19) {
          pending.completer.completeError(
            TelegramRpcException(
              result.intOf('error_code'),
              result.stringOf('error_message'),
            ),
          );
        } else {
          pending.completer.complete(result);
        }
      case 0x62d6b459: // msgs_ack
      case 0x347773c5: // pong
      case 0x276d3ec6: // msg_detailed_info
      case 0x809db6df: // msg_new_detailed_info
      case 0xae500895: // future_salts
        telegramParseObjectBody(reader, ctor);
      case 0x9ec20908: // new_session_created
        final object = telegramParseObjectBody(reader, ctor);
        _serverSalt = object.intOf('server_salt');
      case 0xedab447b: // bad_server_salt
        final object = telegramParseObjectBody(reader, ctor);
        _serverSalt = object.intOf('new_server_salt');
        // 盐已更新：把在途请求以新盐重发一次。
        _resendPending();
      case 0xa7eff811: // bad_msg_notification
        final object = telegramParseObjectBody(reader, ctor);
        final badId = object.intOf('bad_msg_id');
        final pending = _pending.remove(badId);
        pending?.completer.completeError(
          TelegramProtocolException(
            '服务器拒绝消息（bad_msg ${object.intOf('error_code')}）',
          ),
        );
      default:
        // updates 等推送：解析得动就解析，解析不动忽略，不打断请求。
        try {
          telegramParseObjectBody(reader, ctor);
        } catch (_) {}
    }
  }

  TlObject _parseRpcResult(TlReader reader) {
    final ctor = reader.uint32();
    if (ctor == 0x3072cfa1) {
      final packed = reader.bytes();
      return telegramParseObject(
        TlReader(Uint8List.fromList(gzip.decode(packed))),
      );
    }
    if (ctor == 0x1cb5c415) {
      final count = reader.int32();
      return TlObject(ctor, {
        'items': [for (var i = 0; i < count; i++) telegramParseObject(reader)],
      });
    }
    return telegramParseObjectBody(reader, ctor);
  }

  final Map<int, Uint8List> _pendingBodies = {};

  void _resendPending() {
    final entries = _pendingBodies.entries.toList();
    _pendingBodies.clear();
    for (final entry in entries) {
      final pending = _pending.remove(entry.key);
      if (pending == null) continue;
      final msgId = _sendEncrypted(entry.value);
      _pending[msgId] = pending;
      _pendingBodies[msgId] = entry.value;
    }
  }

  // --- 发送 ---------------------------------------------------------------

  int _sendEncrypted(Uint8List body) {
    final authKey = _authKey;
    if (authKey == null) throw TelegramProtocolException('auth_key 未创建');
    final msgId = _nextMsgId();
    final seqNo = _seqNo * 2 + 1;
    _seqNo++;
    final plainBuilder = BytesBuilder();
    final header = ByteData(32);
    header.setInt64(0, _serverSalt, Endian.little);
    header.setInt64(8, _sessionId, Endian.little);
    header.setInt64(16, msgId, Endian.little);
    header.setInt32(24, seqNo, Endian.little);
    header.setInt32(28, body.length, Endian.little);
    plainBuilder.add(header.buffer.asUint8List());
    plainBuilder.add(body);
    var plain = plainBuilder.toBytes();
    final padLength = 12 + ((-(plain.length + 12)) % 16);
    final rng = Random.secure();
    plain = Uint8List.fromList([
      ...plain,
      ...List.generate(padLength, (_) => rng.nextInt(256)),
    ]);
    final msgKey = telegramMsgKey(authKey, plain, 0);
    final derived = telegramAesKeyIv(authKey, msgKey, 0);
    final encrypted = telegramAesIge(
      plain,
      derived.key,
      derived.iv,
      encrypt: true,
    );
    final packet = BytesBuilder();
    final keyId = ByteData(8)..setInt64(0, _authKeyId, Endian.little);
    packet.add(keyId.buffer.asUint8List());
    packet.add(msgKey);
    packet.add(encrypted);
    _sendPacket(packet.toBytes());
    return msgId;
  }

  Future<TlObject> _sendPlain(Uint8List body) {
    final msgId = _nextMsgId();
    final completer = Completer<TlObject>();
    _plainPending[msgId] = completer;
    final packet = BytesBuilder();
    final header = ByteData(20);
    header.setInt64(0, 0, Endian.little);
    header.setInt64(8, msgId, Endian.little);
    header.setInt32(16, body.length, Endian.little);
    packet.add(header.buffer.asUint8List());
    packet.add(body);
    _sendPacket(packet.toBytes());
    return completer.future;
  }

  Future<void> _ping() async {
    if (!isConnected || _authKey == null) return;
    final writer = TlWriter()
      ..uint32(0xf3427b8c) // ping_delay_disconnect
      ..int64(_randomInt64())
      ..int32(75);
    _sendEncrypted(writer.build());
  }

  /// 发起 API 调用。首包自动包 invokeWithLayer+initConnection；
  /// FLOOD_WAIT ≤10 秒自动等一轮重试一次。
  Future<TlObject> invoke(
    Uint8List body, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    await connect();
    var payload = body;
    if (!_initialized) {
      payload = _wrapInitConnection(body);
      _initialized = true;
    }
    try {
      return await _invokeOnce(payload).timeout(timeout);
    } on TelegramRpcException catch (e) {
      final flood = RegExp(r'FLOOD_WAIT_(\d+)').firstMatch(e.text);
      if (flood != null) {
        final seconds = int.parse(flood.group(1)!);
        if (seconds <= 10) {
          await Future<void>.delayed(Duration(seconds: seconds + 1));
          return _invokeOnce(body).timeout(timeout);
        }
      }
      rethrow;
    }
  }

  Future<TlObject> _invokeOnce(Uint8List body) {
    final completer = Completer<TlObject>();
    final msgId = _sendEncrypted(body);
    _pending[msgId] = _PendingRequest(completer);
    _pendingBodies[msgId] = body;
    return completer.future.whenComplete(() {
      _pendingBodies.remove(msgId);
    });
  }

  Uint8List _wrapInitConnection(Uint8List query) {
    final writer = TlWriter()
      ..uint32(0xda9b0d0d) // invokeWithLayer
      ..int32(telegramLayer)
      ..uint32(0xc1cd5ea9) // initConnection
      ..int32(0) // flags
      ..int32(apiId)
      ..string('鸿蒙视界')
      ..string('HarmonyOS')
      ..string('2026.12.95')
      ..string('zh')
      ..string('')
      ..string('zh')
      ..raw(query);
    return writer.build();
  }

  // --- auth_key 创建 ------------------------------------------------------

  Future<void> _createAuthKey() async {
    final rng = Random.secure();
    Uint8List randomBytes(int count) =>
        Uint8List.fromList(List.generate(count, (_) => rng.nextInt(256)));
    final nonce = randomBytes(16);

    final reqPq = TlWriter()
      ..uint32(0xbe7e8ef1) // req_pq_multi
      ..raw(nonce);
    final resPq = await _sendPlain(reqPq.build());
    if (resPq.id != 0x05162463) {
      throw TelegramProtocolException('req_pq 回包异常');
    }
    // resPQ 字段未登记 schema（明文阶段手解）：nonce/server_nonce/
    // pq/server_public_key_fingerprints —— 上面 parse 已按 schema
    // 走，这里要求登记，见 telegramTlSchema 补充登记。
    final serverNonce = resPq.bytesOf('server_nonce')!;
    final pqBytes = resPq.bytesOf('pq')!;
    final fingerprints = resPq.listOf('fingerprints').cast<int>();
    if (!fingerprints.contains(telegramServerRsaFingerprint)) {
      throw TelegramProtocolException(
        '服务器 RSA 指纹不认识（${fingerprints.map((f) => f.toUnsigned(64).toRadixString(16)).join(',')}），'
        '无法安全创建 auth_key',
      );
    }
    final pq = _bytesToBigInt(pqBytes);
    final (p, q) = telegramFactorizePq(pq);
    final pBytes = _bigIntToBytes(p, (p.bitLength + 7) ~/ 8);
    final qBytes = _bigIntToBytes(q, (q.bitLength + 7) ~/ 8);
    final newNonce = randomBytes(32);

    final inner = TlWriter()
      ..uint32(0x83c95aec) // p_q_inner_data
      ..bytes(pqBytes)
      ..bytes(pBytes)
      ..bytes(qBytes)
      ..raw(nonce)
      ..raw(serverNonce)
      ..raw(newNonce);
    final encryptedData = telegramRsaPad(inner.build(), random: rng);

    final reqDh = TlWriter()
      ..uint32(0xd712e4be) // req_DH_params
      ..raw(nonce)
      ..raw(serverNonce)
      ..bytes(pBytes)
      ..bytes(qBytes)
      ..int64(telegramServerRsaFingerprint)
      ..bytes(encryptedData);
    final dhParams = await _sendPlain(reqDh.build());
    if (dhParams.id == 0x79cb045d) {
      throw TelegramProtocolException('服务器拒绝 DH 参数（server_DH_params_fail）');
    }
    if (dhParams.id != 0xd0e8075c) {
      throw TelegramProtocolException('req_DH_params 回包异常');
    }
    final encryptedAnswer = dhParams.bytesOf('encrypted_answer')!;
    final tmpKey = Uint8List.fromList([
      ..._sha1([...newNonce, ...serverNonce]),
      ...Uint8List.sublistView(_sha1([...serverNonce, ...newNonce]), 0, 12),
    ]);
    final tmpIv = Uint8List.fromList([
      ...Uint8List.sublistView(_sha1([...serverNonce, ...newNonce]), 12, 20),
      ..._sha1([...newNonce, ...newNonce]),
      ...Uint8List.sublistView(newNonce, 0, 4),
    ]);
    final answerPlain = telegramAesIge(
      encryptedAnswer,
      tmpKey,
      tmpIv,
      encrypt: false,
    );
    // answer = SHA1(inner) + inner + padding。
    final innerReader = TlReader(answerPlain, 20);
    final dhInner = telegramParseObject(innerReader);
    if (dhInner.id != 0xb5890dba) {
      throw TelegramProtocolException('server_DH_inner_data 异常');
    }
    final g = dhInner.intOf('g');
    final dhPrime = _bytesToBigInt(dhInner.bytesOf('dh_prime')!);
    final gA = _bytesToBigInt(dhInner.bytesOf('g_a')!);
    if (dhPrime.bitLength != 2048 || g < 2 || g > 7) {
      throw TelegramProtocolException('DH 参数不合规');
    }
    if (gA <= BigInt.one || gA >= dhPrime - BigInt.one) {
      throw TelegramProtocolException('g_a 不合规');
    }
    final bSecret = _bytesToBigInt(randomBytes(256));
    final gB = BigInt.from(g).modPow(bSecret, dhPrime);
    final authKeyValue = gA.modPow(bSecret, dhPrime);
    final authKey = _bigIntToBytes(authKeyValue, 256);

    final clientInner = TlWriter()
      ..uint32(0x6643b654) // client_DH_inner_data
      ..raw(nonce)
      ..raw(serverNonce)
      ..int64(0) // retry_id
      ..bytes(_bigIntToBytes(gB, 256));
    final clientInnerBytes = clientInner.build();
    var clientPlain = Uint8List.fromList([
      ..._sha1(clientInnerBytes),
      ...clientInnerBytes,
    ]);
    final pad = (-clientPlain.length) % 16;
    if (pad > 0) {
      clientPlain = Uint8List.fromList([...clientPlain, ...randomBytes(pad)]);
    }
    final clientEncrypted = telegramAesIge(
      clientPlain,
      tmpKey,
      tmpIv,
      encrypt: true,
    );
    final setClient = TlWriter()
      ..uint32(0xf5045f1f) // set_client_DH_params
      ..raw(nonce)
      ..raw(serverNonce)
      ..bytes(clientEncrypted);
    final dhGen = await _sendPlain(setClient.build());
    if (dhGen.id != 0x3bcbf734) {
      throw TelegramProtocolException(
        'DH 生成未确认（${dhGen.id.toRadixString(16)}）',
      );
    }
    _authKey = authKey;
    final saltBytes = _xor(
      Uint8List.sublistView(newNonce, 0, 8),
      Uint8List.sublistView(serverNonce, 0, 8),
    );
    _serverSalt = ByteData.sublistView(saltBytes).getInt64(0, Endian.little);
  }
}
