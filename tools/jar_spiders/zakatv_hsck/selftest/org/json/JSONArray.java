package org.json;
import java.util.ArrayList;
import java.util.List;
/** Selftest-only minimal org.json. */
public class JSONArray {
    final List<Object> list = new ArrayList<Object>();
    public JSONArray() {}
    public JSONArray put(Object v) { list.add(v); return this; }
    public int length() { return list.size(); }
    public Object opt(int i) { return i >= 0 && i < list.size() ? list.get(i) : null; }
    public JSONObject optJSONObject(int i) {
        Object v = opt(i);
        return v instanceof JSONObject ? (JSONObject) v : null;
    }
    public JSONArray optJSONArray(int i) {
        Object v = opt(i);
        return v instanceof JSONArray ? (JSONArray) v : null;
    }
    public String optString(int i) { Object v = opt(i); return v == null ? "" : String.valueOf(v); }
    public String toString() {
        StringBuilder sb = new StringBuilder("[");
        for (int i = 0; i < list.size(); i++) {
            if (i > 0) sb.append(',');
            sb.append(JSONObject.stringify(list.get(i)));
        }
        return sb.append(']').toString();
    }
}
