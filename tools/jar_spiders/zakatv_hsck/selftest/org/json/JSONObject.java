package org.json;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.Map;
/** Selftest-only minimal org.json (parse + serialize). */
public class JSONObject {
    final LinkedHashMap<String, Object> map = new LinkedHashMap<String, Object>();
    public JSONObject() {}
    public JSONObject(String s) throws JSONException {
        Object v = new Parser(s).parseValue();
        if (!(v instanceof JSONObject)) throw new JSONException("not object");
        map.putAll(((JSONObject) v).map);
    }
    public JSONObject put(String k, Object v) { map.put(k, v); return this; }
    public JSONObject put(String k, int v) { map.put(k, Integer.valueOf(v)); return this; }
    public JSONObject put(String k, long v) { map.put(k, Long.valueOf(v)); return this; }
    public JSONObject put(String k, boolean v) { map.put(k, Boolean.valueOf(v)); return this; }
    public boolean has(String k) { return map.containsKey(k); }
    public Object opt(String k) { return map.get(k); }
    public String optString(String k) { return optString(k, ""); }
    public String optString(String k, String def) {
        Object v = map.get(k);
        if (v == null || v == NULL) return def;
        return String.valueOf(v);
    }
    public int optInt(String k) { return optInt(k, 0); }
    public int optInt(String k, int def) {
        Object v = map.get(k);
        if (v instanceof Number) return ((Number) v).intValue();
        try { return Integer.parseInt(String.valueOf(v).trim()); } catch (Exception e) { return def; }
    }
    public boolean optBoolean(String k, boolean def) {
        Object v = map.get(k);
        return v instanceof Boolean ? ((Boolean) v).booleanValue() : def;
    }
    public JSONArray optJSONArray(String k) {
        Object v = map.get(k);
        return v instanceof JSONArray ? (JSONArray) v : null;
    }
    public JSONObject optJSONObject(String k) {
        Object v = map.get(k);
        return v instanceof JSONObject ? (JSONObject) v : null;
    }
    public Iterator<String> keys() { return map.keySet().iterator(); }
    public String toString() {
        StringBuilder sb = new StringBuilder("{");
        boolean first = true;
        for (Map.Entry<String, Object> e : map.entrySet()) {
            if (!first) sb.append(',');
            first = false;
            sb.append(quote(e.getKey())).append(':').append(stringify(e.getValue()));
        }
        return sb.append('}').toString();
    }
    static final Object NULL = new Object() { public String toString() { return "null"; } };
    static String stringify(Object v) {
        if (v == null || v == NULL) return "null";
        if (v instanceof JSONObject || v instanceof JSONArray) return v.toString();
        if (v instanceof Number || v instanceof Boolean) return String.valueOf(v);
        return quote(String.valueOf(v));
    }
    static String quote(String s) {
        StringBuilder sb = new StringBuilder("\"");
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            switch (c) {
                case '"': sb.append("\\\""); break;
                case '\\': sb.append("\\\\"); break;
                case '\n': sb.append("\\n"); break;
                case '\r': sb.append("\\r"); break;
                case '\t': sb.append("\\t"); break;
                case '\b': sb.append("\\b"); break;
                case '\f': sb.append("\\f"); break;
                default:
                    if (c < 0x20) sb.append(String.format("\\u%04x", (int) c));
                    else sb.append(c);
            }
        }
        return sb.append('"').toString();
    }
    static class Parser {
        private final String s; private int i;
        Parser(String s) { this.s = s == null ? "" : s; }
        Object parseValue() throws JSONException {
            skip();
            if (i >= s.length()) throw new JSONException("eof");
            char c = s.charAt(i);
            if (c == '{') return parseObject();
            if (c == '[') return parseArray();
            if (c == '"') return parseString();
            if (s.startsWith("true", i)) { i += 4; return Boolean.TRUE; }
            if (s.startsWith("false", i)) { i += 5; return Boolean.FALSE; }
            if (s.startsWith("null", i)) { i += 4; return NULL; }
            return parseNumber();
        }
        JSONObject parseObject() throws JSONException {
            JSONObject o = new JSONObject();
            i++; skip();
            if (i < s.length() && s.charAt(i) == '}') { i++; return o; }
            while (true) {
                skip();
                String k = parseString();
                skip(); expect(':');
                o.map.put(k, parseValue());
                skip();
                if (i < s.length() && s.charAt(i) == ',') { i++; continue; }
                expect('}');
                return o;
            }
        }
        JSONArray parseArray() throws JSONException {
            JSONArray a = new JSONArray();
            i++; skip();
            if (i < s.length() && s.charAt(i) == ']') { i++; return a; }
            while (true) {
                a.list.add(parseValue());
                skip();
                if (i < s.length() && s.charAt(i) == ',') { i++; continue; }
                expect(']');
                return a;
            }
        }
        String parseString() throws JSONException {
            expect('"');
            StringBuilder sb = new StringBuilder();
            while (i < s.length()) {
                char c = s.charAt(i++);
                if (c == '"') return sb.toString();
                if (c == '\\' && i < s.length()) {
                    char e = s.charAt(i++);
                    switch (e) {
                        case 'n': sb.append('\n'); break;
                        case 'r': sb.append('\r'); break;
                        case 't': sb.append('\t'); break;
                        case 'b': sb.append('\b'); break;
                        case 'f': sb.append('\f'); break;
                        case 'u': sb.append((char) Integer.parseInt(s.substring(i, i + 4), 16)); i += 4; break;
                        default: sb.append(e);
                    }
                } else sb.append(c);
            }
            throw new JSONException("unterminated string");
        }
        Object parseNumber() throws JSONException {
            int start = i;
            while (i < s.length() && "-+0123456789.eE".indexOf(s.charAt(i)) >= 0) i++;
            String n = s.substring(start, i);
            try {
                if (n.indexOf('.') >= 0 || n.indexOf('e') >= 0 || n.indexOf('E') >= 0) return Double.valueOf(n);
                return Long.valueOf(n);
            } catch (Exception e) { throw new JSONException("bad number " + n); }
        }
        void skip() { while (i < s.length() && Character.isWhitespace(s.charAt(i))) i++; }
        void expect(char c) throws JSONException {
            if (i >= s.length() || s.charAt(i) != c) throw new JSONException("expected " + c + " at " + i);
            i++;
        }
    }
}
