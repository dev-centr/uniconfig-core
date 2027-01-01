module uniconfig.core.profiles;

import std.algorithm : canFind;
import std.array : appender;
import std.file : dirEntries, SpanMode, exists, readText, isFile, isDir;
import std.path : buildPath, globMatch, baseName, dirName, absolutePath;
import std.string : startsWith, toLower;
import sdlang;
import uniconfig.core.format;
import uniconfig.core.schema;

struct ConfigProfile
{
    string id;
    string title;
    string[] globs;
    ConfigFormat format = ConfigFormat.unknown;
    string schemaPath; /// relative to the catalog file, or `bundled:<name>`
    string lifecyclePath; /// key-status index relative to the catalog file
    string description;
    /// Registered catalog source (`catalog-index.sdl`) or `bundled`.
    string sourceId;
    string catalogPath;
    string repositoryUrl;
    bool repositoryClosedSource;
}

ConfigProfile[] loadProfileCatalog(string sdlText, string catalogDir = ".")
{
    ConfigProfile[] acc;
    auto doc = parseSource(sdlText, catalogDir);
    foreach (tag; doc.tags)
    {
        if (tag.name != "profile")
            continue;
        ConfigProfile p;
        if (tag.values.length)
            p.id = tag.values[0].get!string;
        foreach (child; tag.tags)
        {
            if (child.values.length == 0)
                continue;
            auto v = child.values[0].get!string;
            switch (child.name)
            {
            case "title":
                p.title = v;
                break;
            case "glob":
                p.globs ~= v;
                break;
            case "format":
                p.format = parseFormatName(v);
                break;
            case "schema":
                p.schemaPath = v;
                break;
            case "lifecycle":
                p.lifecyclePath = v;
                break;
            case "description":
                p.description = v;
                break;
            default:
                break;
            }
        }
        if (p.title.length == 0)
            p.title = p.id;
        acc ~= p;
    }
    return acc;
}

ConfigProfile[] loadProfileCatalogKdl(string kdlText, string catalogDir = ".")
{
    import std.string : endsWith, indexOf, splitLines, strip;

    ConfigProfile[] acc;
    bool inProfile;
    ConfigProfile cur;
    foreach (rawLine; kdlText.splitLines)
    {
        auto line = rawLine.strip;
        if (!line.length || line.startsWith("//") || line.startsWith("#"))
            continue;
        if (line == "}" || line == "};")
        {
            if (inProfile)
            {
                if (cur.title.length == 0)
                    cur.title = cur.id;
                if (cur.id.length)
                    acc ~= cur;
                cur = ConfigProfile.init;
                inProfile = false;
            }
            continue;
        }
        if (!inProfile && line.startsWith("profile ") && line.endsWith("{"))
        {
            auto name = line["profile ".length .. $ - 1].strip;
            if (name.length >= 2 && name[0] == '"' && name[$ - 1] == '"')
                name = name[1 .. $ - 1];
            cur = ConfigProfile.init;
            cur.id = name;
            inProfile = true;
            continue;
        }
        if (inProfile)
        {
            const sp = line.indexOf(' ');
            if (sp <= 0)
                continue;
            const key = line[0 .. sp].strip;
            auto v = line[sp + 1 .. $].strip;
            if (v.length >= 2 && v[0] == '"' && v[$ - 1] == '"')
                v = v[1 .. $ - 1];
            switch (key)
            {
            case "title":
                cur.title = v;
                break;
            case "glob":
                cur.globs ~= v;
                break;
            case "format":
                cur.format = parseFormatName(v);
                break;
            case "schema":
                cur.schemaPath = v;
                break;
            case "lifecycle":
                cur.lifecyclePath = v;
                break;
            case "description":
                cur.description = v;
                break;
            default:
                break;
            }
        }
    }
    return acc;
}

ConfigProfile[] loadProfileCatalogFile(string path)
{
    auto txt = readText(path);
    auto low = path.toLower;
    if (low.length > 4 && low[$ - 4 .. $] == ".kdl")
        return loadProfileCatalogKdl(txt, dirName(path));
    return loadProfileCatalog(txt, dirName(path));
}

ConfigProfile[] loadProfileDirectory(string dir)
{
    ConfigProfile[] acc;
    if (!exists(dir) || !isDir(dir))
        return acc;
    foreach (e; dirEntries(dir, SpanMode.shallow))
    {
        if (!e.isFile)
            continue;
        auto n = baseName(e.name).toLower;
        const bool isSdl = n.length > 4 && n[$ - 4 .. $] == ".sdl";
        const bool isKdl = n.length > 4 && n[$ - 4 .. $] == ".kdl";
        if (!isSdl && !isKdl)
            continue;
        acc ~= loadProfileCatalogFile(e.name);
    }
    return acc;
}

ConfigProfile* matchProfile(ConfigProfile[] profiles, string filePath)
{
    auto abs = absolutePath(filePath);
    auto bn = baseName(filePath);
    foreach (ref p; profiles)
    {
        foreach (g; p.globs)
        {
            if (globMatch(bn, g) || globMatch(abs, g) || globMatch(filePath, g)
                    || globMatch(abs.replaceSlash, g.replaceSlash))
                return &p;
        }
    }
    return null;
}

private string replaceSlash(string s)
{
    import std.array : replace;
    return s.replace("\\", "/");
}

DocumentSchema schemaForProfile(const ConfigProfile p, string catalogDir, string bundledDir)
{
    auto spec = p.schemaPath;
    if (spec.length == 0)
        return DocumentSchema.init;
    string path;
    if (spec.startsWith("bundled:"))
        path = buildPath(bundledDir, spec["bundled:".length .. $]);
    else
        path = buildPath(catalogDir, spec);
    if (!exists(path))
        return DocumentSchema.init;
    return loadSchemaFile(path);
}

unittest
{
    auto txt = q{
profile "gitconfig" {
    title "Git config"
    glob ".gitconfig"
    glob "**/config"
    format "ini"
    schema "bundled:gitconfig.schema.json"
    lifecycle "gitconfig.keys.json"
    description "User and repo Git configuration"
}
};
    auto ps = loadProfileCatalog(txt);
    assert(ps.length == 1);
    assert(ps[0].id == "gitconfig");
    assert(ps[0].lifecyclePath == "gitconfig.keys.json");
    assert(matchProfile(ps, `/tmp/.gitconfig`) !is null);

    auto kdl = q{
profile npmrc {
    title "npm config"
    glob .npmrc
    format ini
    schema npmrc.schema.json
    lifecycle npmrc.keys.json
}
};
    auto pk = loadProfileCatalogKdl(kdl);
    assert(pk.length == 1);
    assert(pk[0].lifecyclePath == "npmrc.keys.json");
}
