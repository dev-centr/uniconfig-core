module uniconfig.core.versioninfo;

import std.string : strip;

enum string coreName = "uniconfig-core";
enum string coreVersion = import("VERSION").strip;
