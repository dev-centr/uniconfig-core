module uniconfig.core.lifecycle;

import std.algorithm : canFind;
import std.file : exists, readText;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : buildPath;
import std.string : startsWith;
import uniconfig.core.format;
import uniconfig.core.profiles;
import uniconfig.core.schema;
import uniconfig.core.tree;

/// Support stage for a catalogued config key.
/// FreeCLI Config Lifecycle uses active/deprecated/expired/unknown.
/// UniConfig also records `hidden` for keys a tool still sees but does not document.
enum KeyStage
{
    active,
    hidden,
    deprecated_, /// JSON/wire value: "deprecated"
    expired,
    unknown,
}

string toString(KeyStage s) pure @safe
{
    final switch (s)
    {
    case KeyStage.active:
        return "active";
    case KeyStage.hidden:
        return "hidden";
    case KeyStage.deprecated_:
        return "deprecated";
    case KeyStage.expired:
        return "expired";
    case KeyStage.unknown:
        return "unknown";
    }
}

KeyStage parseKeyStage(string s) pure @safe
{
    switch (s)
    {
    case "active":
        return KeyStage.active;
    case "hidden":
        return KeyStage.hidden;
    case "deprecated":
        return KeyStage.deprecated_;
    case "expired":
        return KeyStage.expired;
    case "unknown":
        return KeyStage.unknown;
    default:
        return KeyStage.unknown;
    }
}

/// One row in a profile lifecycle index.
struct LifecycleKey
{
    string name;
    KeyStage stage = KeyStage.active;
    string since; /// When this stage became true (tool version or date).
    string until; /// Support end: last honored version, removal version, or "still honored".
    string successor;
    string rationale;
    string message;
    string[] aliases;
}

/// Machine-readable key catalog pointed at by a UniConfig profile.
struct LifecycleCatalog
{
    string tool;
    int catalogVersion = 1;
    string source;
    LifecycleKey[] keys;
    private LifecycleKey[string] byName;

    bool loaded() const
    {
        return source.length > 0 || keys.length > 0;
    }

    void rebuildIndex()
    {
        byName = null;
        foreach (ref rec; keys)
        {
            byName[rec.name] = rec;
            foreach (a; rec.aliases)
                byName[a] = rec;
        }
    }

    bool tryGet(string name, out LifecycleKey rec)
    {
        if (byName.length == 0 && keys.length)
            rebuildIndex();
        if (auto p = name in byName)
        {
            rec = *p;
            return true;
        }
        return false;
    }
}

string jsonStr(JSONValue j, string key)
{
    if (key !in j)
        return "";
    auto v = j[key];
    if (v.type == JSONType.string)
        return v.str;
    return v.toString();
}

LifecycleCatalog lifecycleFromJsonText(string text, string source = "")
{
    auto root = parseJSON(text);
    LifecycleCatalog c;
    c.source = source;
    if ("tool" in root && root["tool"].type == JSONType.string)
        c.tool = root["tool"].str;
    if ("catalogVersion" in root)
    {
        auto v = root["catalogVersion"];
        if (v.type == JSONType.integer)
            c.catalogVersion = cast(int) v.integer;
        else if (v.type == JSONType.uinteger)
            c.catalogVersion = cast(int) v.uinteger;
    }
    if ("keys" !in root || root["keys"].type != JSONType.array)
        return c;
    foreach (ref node; root["keys"].array)
    {
        if (node.type != JSONType.object)
            continue;
        LifecycleKey rec;
        rec.name = jsonStr(node, "name");
        if (rec.name.length == 0)
            continue;
        auto stage = jsonStr(node, "status");
        if (stage.length == 0)
            stage = jsonStr(node, "stage");
        rec.stage = parseKeyStage(stage.length ? stage : "unknown");
        rec.since = jsonStr(node, "since");
        rec.until = jsonStr(node, "until");
        if (rec.until.length == 0)
            rec.until = jsonStr(node, "expiredAfter");
        rec.successor = jsonStr(node, "successor");
        rec.rationale = jsonStr(node, "rationale");
        rec.message = jsonStr(node, "message");
        if ("aliases" in node && node["aliases"].type == JSONType.array)
        {
            foreach (a; node["aliases"].array)
                if (a.type == JSONType.string)
                    rec.aliases ~= a.str;
        }
        c.keys ~= rec;
    }
    c.rebuildIndex();
    return c;
}

LifecycleCatalog loadLifecycleFile(string path)
{
    return lifecycleFromJsonText(readText(path), path);
}

LifecycleCatalog lifecycleForProfile(const ConfigProfile p, string catalogDir, string bundledDir)
{
    auto spec = p.lifecyclePath;
    if (spec.length == 0)
        return LifecycleCatalog.init;
    string path;
    if (spec.startsWith("bundled:"))
        path = buildPath(bundledDir, spec["bundled:".length .. $]);
    else
        path = buildPath(catalogDir, spec);
    if (!exists(path))
        return LifecycleCatalog.init;
    return loadLifecycleFile(path);
}

string lifecycleCaption(const ConfigNode n)
{
    if (n is null || n.lifecycleStage.length == 0 || n.lifecycleStage == "active")
        return "";
    string s = n.lifecycleStage;
    if (n.lifecycleSince.length)
        s ~= " since " ~ n.lifecycleSince;
    if (n.lifecycleUntil.length)
        s ~= " until " ~ n.lifecycleUntil;
    return s;
}

bool notableStage(string stage)
{
    return stage == "hidden" || stage == "deprecated" || stage == "expired" || stage == "unknown";
}

private ConfigNode findKeyNode(ConfigNode root, string name, ConfigFormat fmt)
{
    if (root is null)
        return null;
    if (auto c = root.child(name))
        return c;
    const flatIni = fmt == ConfigFormat.ini || fmt == ConfigFormat.cfg;
    if (!flatIni && name.canFind('.'))
        return root.childAt(name);
    return null;
}

private ConfigNode ensureKeyNode(ConfigNode root, string name, ConfigFormat fmt)
{
    if (auto existing = findKeyNode(root, name, fmt))
        return existing;
    const flatIni = fmt == ConfigFormat.ini || fmt == ConfigFormat.cfg;
    if (!flatIni && name.canFind('.'))
    {
        auto segs = splitDots(name);
        auto cur = root;
        string path;
        foreach (i, seg; segs)
        {
            path = joinPath(path, seg);
            auto next = cur.child(seg);
            if (next is null)
            {
                next = new ConfigNode;
                next.key = seg;
                next.path = path;
                next.fromSchema = true;
                next.included = false;
                next.schemaType = i + 1 == segs.length ? "string" : "object";
                next.group = "Lifecycle";
                next.title = seg;
                cur.putChild(next);
            }
            cur = next;
        }
        return cur;
    }
    auto n = new ConfigNode;
    n.key = name;
    n.path = name;
    n.title = name;
    n.fromSchema = true;
    n.included = false;
    n.schemaType = "string";
    n.group = "Lifecycle";
    root.putChild(n);
    return n;
}

private void annotate(ConfigNode n, const LifecycleKey rec)
{
    n.lifecycleStage = toString(rec.stage);
    n.lifecycleSince = rec.since;
    n.lifecycleUntil = rec.until;
    n.lifecycleSuccessor = rec.successor;
    n.lifecycleMessage = rec.message;
    if (n.description.length == 0 && rec.message.length)
        n.description = rec.message;
    else if (rec.message.length && !n.description.canFind(rec.message))
        n.description = n.description ~ " " ~ rec.message;
    if (rec.successor.length && rec.stage != KeyStage.active)
    {
        auto hint = "Successor: " ~ rec.successor;
        if (!n.description.canFind(hint))
            n.description = (n.description.length ? n.description ~ " " : "") ~ hint;
    }
}

/// Overlay JSON Schema `deprecated` / `x-uniconfig-stage` onto merged nodes.
void applySchemaLifecycle(ConfigNode merged, DocumentSchema schema)
{
    void walk(ConfigNode node, FieldSchema field)
    {
        foreach (prop; field.properties)
        {
            auto child = node ? node.child(prop.name) : null;
            if (child is null)
                continue;
            if (child.lifecycleStage.length == 0)
            {
                if (prop.lifecycleStage.length)
                    child.lifecycleStage = prop.lifecycleStage;
                else if (prop.deprecated_)
                    child.lifecycleStage = "deprecated";
                if (prop.lifecycleSince.length)
                    child.lifecycleSince = prop.lifecycleSince;
                if (prop.lifecycleUntil.length)
                    child.lifecycleUntil = prop.lifecycleUntil;
            }
            if (prop.properties.length)
                walk(child, prop);
        }
    }
    if (merged !is null)
        walk(merged, schema.root);
}

/// Catalog overlay: annotate matching keys and keep hidden/deprecated/expired keys visible.
void applyLifecycleCatalog(ConfigNode merged, ref LifecycleCatalog catalog, ConfigFormat fmt = ConfigFormat.unknown)
{
    if (merged is null || !catalog.loaded)
        return;
    catalog.rebuildIndex();
    foreach (rec; catalog.keys)
    {
        if (rec.stage == KeyStage.active)
        {
            if (auto n = findKeyNode(merged, rec.name, fmt))
                annotate(n, rec);
            continue;
        }
        auto n = ensureKeyNode(merged, rec.name, fmt);
        n.fromSchema = true;
        annotate(n, rec);
        if (n.group.length == 0)
            n.group = "Lifecycle";
    }
}

/// Mark file keys that neither the schema nor the lifecycle index names.
void markUnknownFileKeys(ConfigNode merged, DocumentSchema schema, ref LifecycleCatalog catalog)
{
    if (merged is null)
        return;
    bool schemaHas(string path, string key)
    {
        if (merged.child(key) !is null && merged.child(key).fromSchema)
            return true;
        foreach (prop; schema.root.properties)
        {
            if (prop.name == key || prop.path == path)
                return true;
        }
        return false;
    }
    foreach (n; merged.walkLeaves)
    {
        if (!n.fromFile)
            continue;
        LifecycleKey rec;
        if (catalog.tryGet(n.path, rec) || catalog.tryGet(n.key, rec))
            continue;
        if (n.fromSchema || schemaHas(n.path, n.key))
            continue;
        if (n.lifecycleStage.length == 0)
            n.lifecycleStage = "unknown";
    }
}

struct LifecycleFinding
{
    string path;
    string stage;
    string since;
    string until;
    string successor;
    string message;
}

LifecycleFinding[] lifecycleFindings(ConfigNode merged)
{
    LifecycleFinding[] acc;
    if (merged is null)
        return acc;
    foreach (n; merged.walkLeaves)
    {
        if (!notableStage(n.lifecycleStage))
            continue;
        if (!n.fromFile && n.lifecycleStage == "unknown")
            continue;
        LifecycleFinding f;
        f.path = n.path.length ? n.path : n.key;
        f.stage = n.lifecycleStage;
        f.since = n.lifecycleSince;
        f.until = n.lifecycleUntil;
        f.successor = n.lifecycleSuccessor;
        f.message = n.lifecycleMessage.length ? n.lifecycleMessage : n.description;
        acc ~= f;
    }
    return acc;
}

unittest
{
    auto cat = lifecycleFromJsonText(`{
      "tool": "npm",
      "catalogVersion": 1,
      "keys": [
        {
          "name": "cache-min",
          "status": "deprecated",
          "since": "unpublished",
          "until": "still honored in npm 12",
          "successor": "prefer-offline",
          "message": "DEPRECATED: prefer --prefer-offline"
        },
        {
          "name": "shrinkwrap",
          "status": "expired",
          "since": "12.0.0",
          "expiredAfter": "11",
          "successor": "package-lock"
        },
        {
          "name": "strict-dep-builds",
          "stage": "hidden",
          "since": "unpublished",
          "until": "ignored by npm",
          "successor": "pnpm strictDepBuilds"
        }
      ]
    }`);
    assert(cat.keys.length == 3);
    LifecycleKey rec;
    assert(cat.tryGet("shrinkwrap", rec));
    assert(rec.stage == KeyStage.expired);
    assert(rec.until == "11");

    auto file = nodeFromJson(JSONValue(["cache-min": JSONValue(9999)]));
    DocumentSchema ds;
    ds.root.type = "object";
    auto merged = new ConfigNode;
    merged.fromSchema = true;
    merged.schemaType = "object";
    auto present = new ConfigNode;
    present.key = "cache-min";
    present.path = "cache-min";
    present.fromFile = true;
    present.fromSchema = true;
    present.value = JSONValue(9999);
    merged.putChild(present);

    applyLifecycleCatalog(merged, cat, ConfigFormat.ini);
    auto cache = merged.child("cache-min");
    assert(cache.lifecycleStage == "deprecated");
    assert(cache.lifecycleUntil == "still honored in npm 12");
    auto shrink = merged.child("shrinkwrap");
    assert(shrink !is null);
    assert(shrink.lifecycleStage == "expired");
    assert(!shrink.fromFile);
    auto hidden = merged.child("strict-dep-builds");
    assert(hidden.lifecycleStage == "hidden");
    assert(lifecycleFindings(merged).length >= 3);
    assert(lifecycleCaption(cache).canFind("deprecated"));
}
