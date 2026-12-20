/**
 * Registry of applications and engines managed by UniConfig (`apps-registry.sdl`).
 *
 * Apps register themselves idempotently on startup so they appear on UniConfig's
 * Home screen with direct links to edit their schema-validated config files.
 */
module uniconfig.core.app_registry;

import sdlang;
import std.array : appender;
import std.datetime : Clock;
import std.file : exists, readText;
import std.path : absolutePath, buildPath;
import std.string : replace;
import uniconfig.core.atomic_io : atomicWriteFile;
import uniconfig.core.registry : defaultConfigDir;

struct AppConfigEntry
{
    string appId;
    string displayName;
    string description;
    string configPath;
    string schemaPath;
    string format = "json";
    string category = "Application";
    string schemaVersion = "1";
    string updatedAt;
}

string defaultAppRegistryPath() @trusted
{
    return buildPath(defaultConfigDir(), "apps-registry.sdl");
}

AppConfigEntry[] loadAppRegistry(string path = null) @trusted
{
    const p = path.length ? path : defaultAppRegistryPath();
    AppConfigEntry[] acc;
    if (!exists(p))
        return acc;
    try
    {
        auto doc = parseSource(readText(p), p);
        foreach (tag; doc.tags)
        {
            if (tag.name != "app")
                continue;
            AppConfigEntry e;
            if (tag.values.length)
                e.appId = tag.values[0].get!string;
            foreach (child; tag.tags)
            {
                if (!child.values.length)
                    continue;
                const v = child.values[0].get!string;
                switch (child.name)
                {
                case "display-name":
                    e.displayName = v;
                    break;
                case "description":
                    e.description = v;
                    break;
                case "config-path":
                    e.configPath = v;
                    break;
                case "schema-path":
                    e.schemaPath = v;
                    break;
                case "format":
                    e.format = v;
                    break;
                case "category":
                    e.category = v;
                    break;
                case "schema-version":
                    e.schemaVersion = v;
                    break;
                case "updated-at":
                    e.updatedAt = v;
                    break;
                default:
                    break;
                }
            }
            if (e.appId.length && e.configPath.length)
                acc ~= e;
        }
    }
    catch (Exception)
    {
    }
    return acc;
}

void saveAppRegistry(const AppConfigEntry[] entries, string path = null) @trusted
{
    const p = path.length ? path : defaultAppRegistryPath();
    auto app = appender!string;
    app.put("// UniConfig — registered apps and engine configs\n");
    foreach (e; entries)
    {
        app.put("app \"");
        app.put(esc(e.appId));
        app.put("\" {\n");
        putField(app, "display-name", e.displayName);
        putField(app, "description", e.description);
        putField(app, "config-path", e.configPath);
        putField(app, "schema-path", e.schemaPath);
        putField(app, "format", e.format);
        putField(app, "category", e.category);
        putField(app, "schema-version", e.schemaVersion);
        putField(app, "updated-at", e.updatedAt);
        app.put("}\n");
    }
    atomicWriteFile(p, app.data);
}

/// Idempotently register or update an application config entry.
void registerAppConfig(AppConfigEntry entry, string path = null) @trusted
{
    if (!entry.appId.length || !entry.configPath.length)
        return;
    entry.configPath = absolutePath(entry.configPath);
    if (entry.schemaPath.length)
        entry.schemaPath = absolutePath(entry.schemaPath);
    if (!entry.displayName.length)
        entry.displayName = entry.appId;
    entry.updatedAt = Clock.currTime.toISOExtString;

    auto list = loadAppRegistry(path);
    bool updated;
    foreach (ref e; list)
    {
        if (e.appId == entry.appId)
        {
            e = entry;
            updated = true;
            break;
        }
    }
    if (!updated)
        list ~= entry;
    saveAppRegistry(list, path);
}

bool unregisterAppConfig(string appId, string path = null) @trusted
{
    auto list = loadAppRegistry(path);
    AppConfigEntry[] kept;
    bool removed;
    foreach (e; list)
    {
        if (e.appId == appId)
            removed = true;
        else
            kept ~= e;
    }
    if (!removed)
        return false;
    saveAppRegistry(kept, path);
    return true;
}

private void putField(R)(ref R app, string name, string val)
{
    if (!val.length)
        return;
    app.put("    ");
    app.put(name);
    app.put(" \"");
    app.put(esc(val));
    app.put("\"\n");
}

private string esc(string s) @safe pure
{
    return s.replace(`\`, `\\`).replace(`"`, `\"`);
}

unittest
{
    import std.file : remove, tempDir;

    const idx = buildPath(tempDir, "uniconfig_apps_test.sdl");
    scope (exit)
    {
        if (exists(idx)) remove(idx);
        if (exists(idx ~ ".lock")) remove(idx ~ ".lock");
    }

    registerAppConfig(AppConfigEntry(
        "org.devcentr.vibrato",
        "DevCentr Vibrato",
        "Workspace orchestration suite settings",
        buildPath(tempDir, "ui-settings.json"),
        buildPath(tempDir, "vibrato-settings.schema.json"),
        "json",
        "Developer Tools",
        "1",
    ), idx);

    auto loaded = loadAppRegistry(idx);
    assert(loaded.length == 1);
    assert(loaded[0].appId == "org.devcentr.vibrato");
    assert(loaded[0].displayName == "DevCentr Vibrato");
    assert(unregisterAppConfig("org.devcentr.vibrato", idx));
    assert(loadAppRegistry(idx).length == 0);
}
