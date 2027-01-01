module uniconfig.core.format;

import std.path : baseName, extension;
import std.string : toLower, strip, startsWith;

enum ConfigFormat
{
    unknown,
    json,
    json5,
    yaml,
    toml,
    ini,
    cfg,
    sdlang,
    kdl,
    hcl, /// tfvars / HCL-lite assignments
}

/// Official format documentation for the chrome banner.
string formatSpecUrl(ConfigFormat f)
{
    final switch (f)
    {
    case ConfigFormat.unknown:
        return "";
    case ConfigFormat.json:
    case ConfigFormat.json5:
        return "https://www.json.org/json-en.html";
    case ConfigFormat.yaml:
        return "https://yaml.org/spec/";
    case ConfigFormat.toml:
        return "https://toml.io/";
    case ConfigFormat.ini:
    case ConfigFormat.cfg:
        return "https://en.wikipedia.org/wiki/INI_file";
    case ConfigFormat.sdlang:
        return "https://github.com/Abscissa/SDLang-D";
    case ConfigFormat.kdl:
        return "https://kdl.dev/";
    case ConfigFormat.hcl:
        return "https://developer.hashicorp.com/terraform/language/syntax/configuration";
    }
}

string formatName(ConfigFormat f)
{
    final switch (f)
    {
    case ConfigFormat.unknown:
        return "unknown";
    case ConfigFormat.json:
        return "json";
    case ConfigFormat.json5:
        return "json5";
    case ConfigFormat.yaml:
        return "yaml";
    case ConfigFormat.toml:
        return "toml";
    case ConfigFormat.ini:
        return "ini";
    case ConfigFormat.cfg:
        return "cfg";
    case ConfigFormat.sdlang:
        return "sdlang";
    case ConfigFormat.kdl:
        return "kdl";
    case ConfigFormat.hcl:
        return "hcl";
    }
}

ConfigFormat parseFormatName(string name)
{
    auto n = name.toLower.strip;
    if (n == "json")
        return ConfigFormat.json;
    if (n == "json5")
        return ConfigFormat.json5;
    if (n == "yaml" || n == "yml")
        return ConfigFormat.yaml;
    if (n == "toml")
        return ConfigFormat.toml;
    if (n == "ini")
        return ConfigFormat.ini;
    if (n == "cfg" || n == "conf" || n == "config")
        return ConfigFormat.cfg;
    if (n == "sdlang" || n == "sdl")
        return ConfigFormat.sdlang;
    if (n == "kdl")
        return ConfigFormat.kdl;
    if (n == "hcl" || n == "hcl-lite" || n == "tfvars")
        return ConfigFormat.hcl;
    return ConfigFormat.unknown;
}

ConfigFormat detectFormat(string path, string text)
{
    auto ext = extension(path).toLower;
    if (ext == ".json")
        return ConfigFormat.json;
    if (ext == ".json5")
        return ConfigFormat.json5;
    if (ext == ".yaml" || ext == ".yml")
        return ConfigFormat.yaml;
    if (ext == ".toml")
        return ConfigFormat.toml;
    if (ext == ".ini")
        return ConfigFormat.ini;
    if (ext == ".cfg" || ext == ".conf")
        return ConfigFormat.cfg;
    if (ext == ".sdl")
        return ConfigFormat.sdlang;
    if (ext == ".kdl")
        return ConfigFormat.kdl;
    if (ext == ".tfvars" || ext == ".hcl")
        return ConfigFormat.hcl;

    auto bn = baseName(path).toLower;
    if (bn == ".npmrc" || bn == ".yarnrc" || bn == "auth.ini")
        return ConfigFormat.ini;

    auto t = text.strip;
    if (t.startsWith("{") || t.startsWith("["))
        return ConfigFormat.json;
    if (t.startsWith("---") || looksLikeYaml(t))
        return ConfigFormat.yaml;
    if (looksLikeSdl(t))
        return ConfigFormat.sdlang;
    if (t.canHaveIni())
        return ConfigFormat.ini;
    return ConfigFormat.unknown;
}

private bool looksLikeYaml(string t)
{
    import std.algorithm : canFind;
    return t.canFind(":\n") || t.canFind(": ");
}

private bool looksLikeSdl(string t)
{
    import std.algorithm : canFind;
    return t.canFind(`"`) && !t.canFind("{") && t.canFind("\n");
}

private bool canHaveIni(string t)
{
    import std.algorithm : canFind;
    return t.canFind("[") && t.canFind("]");
}

unittest
{
    assert(detectFormat("x.json", "{}") == ConfigFormat.json);
    assert(detectFormat("a.tfvars", "") == ConfigFormat.hcl);
    assert(detectFormat(".npmrc", "fund=false\n") == ConfigFormat.ini);
    assert(detectFormat("auth.ini", "") == ConfigFormat.ini);
    assert(parseFormatName("SDL") == ConfigFormat.sdlang);
}
