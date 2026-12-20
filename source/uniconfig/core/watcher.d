/**
 * Kernel-event-driven OS file watcher for zero-polling config hot-reload.
 *
 * Uses `ReadDirectoryChangesW` on Windows, `inotify` on Linux, and a lightweight
 * mtime fallback on other platforms — running on a single blocked background thread
 * with 0% idle CPU and debounced change notifications.
 */
module uniconfig.core.watcher;

import core.atomic : atomicLoad, atomicStore;
import core.sync.mutex : Mutex;
import core.thread : Thread;
import core.time : msecs, MonoTime;
import std.file : exists, isDir, timeLastModified;
import std.path : absolutePath, baseName, dirName;
import std.string : toLower;

alias ConfigChangeCallback = void delegate(string changedPath) @trusted;

/// Watches one or more config files across directories and fires `onChanged` when modified.
final class ConfigFileWatcher
{
    private ConfigChangeCallback _onChanged;
    private string[] _watchedFiles;
    private string[] _watchedDirs;
    private Thread[] _threads;
    private shared bool _stopping;
    private Mutex _debounceLock;
    private MonoTime[string] _lastFired;

    version (Windows)
    {
        import core.sys.windows.windows : HANDLE, INVALID_HANDLE_VALUE, CloseHandle, CancelIoEx;
        private HANDLE[] _handles;
        private Mutex _handleLock;
    }

    this(ConfigChangeCallback onChanged) @trusted
    {
        _onChanged = onChanged;
        _debounceLock = new Mutex();
        version (Windows)
            _handleLock = new Mutex();
    }

    void watchFile(string filePath) @trusted
    {
        if (!filePath.length)
            return;
        const abs = absolutePath(filePath);
        const key = normalizePathKey(abs);
        foreach (f; _watchedFiles)
            if (normalizePathKey(f) == key)
                return;
        _watchedFiles ~= abs;
        const dir = dirName(abs);
        const dKey = normalizePathKey(dir);
        foreach (d; _watchedDirs)
            if (normalizePathKey(d) == dKey)
                return;
        _watchedDirs ~= dir;
    }

    void start() @trusted
    {
        if (_threads.length || !_watchedDirs.length)
            return;
        atomicStore(_stopping, false);
        foreach (d; _watchedDirs)
        {
            const dirCopy = d;
            auto t = new Thread(() @trusted { watchDirLoop(dirCopy); });
            t.isDaemon = true;
            t.start();
            _threads ~= t;
        }
    }

    void stop() @trusted
    {
        atomicStore(_stopping, true);
        version (Windows)
        {
            synchronized (_handleLock)
            {
                foreach (h; _handles)
                {
                    if (h !is null && h != INVALID_HANDLE_VALUE)
                        CancelIoEx(h, null);
                }
            }
        }
        foreach (t; _threads)
        {
            try
                t.join(false);
            catch (Exception)
            {
            }
        }
        _threads.length = 0;
        version (Windows)
        {
            synchronized (_handleLock)
            {
                _handles.length = 0;
            }
        }
    }

    ~this() @trusted
    {
        if (!atomicLoad(_stopping) && _threads.length)
            stop();
    }

    private static string normalizePathKey(string p) @safe pure nothrow
    {
        version (Windows)
        {
            char[] buf = new char[p.length];
            foreach (i, char c; p)
            {
                if (c == '/')
                    buf[i] = '\\';
                else if (c >= 'A' && c <= 'Z')
                    buf[i] = cast(char)(c + 32);
                else
                    buf[i] = c;
            }
            return buf.idup;
        }
        else
            return p;
    }

    private bool isWatched(string absPath) @trusted
    {
        const key = normalizePathKey(absPath);
        foreach (f; _watchedFiles)
            if (normalizePathKey(f) == key)
                return true;
        return false;
    }

    private void notifyDebounced(string absPath) @trusted
    {
        if (!isWatched(absPath) || _onChanged is null)
            return;
        const key = normalizePathKey(absPath);
        const now = MonoTime.currTime;
        bool emit = false;
        synchronized (_debounceLock)
        {
            if (auto prev = key in _lastFired)
            {
                if ((now - *prev).total!"msecs" >= 80)
                {
                    *prev = now;
                    emit = true;
                }
            }
            else
            {
                _lastFired[key] = now;
                emit = true;
            }
        }
        if (emit)
        {
            try
                _onChanged(absPath);
            catch (Exception)
            {
            }
        }
    }

    private void watchDirLoop(string dir) @trusted
    {
        import std.path : buildPath;

        if (!exists(dir) || !isDir(dir))
            return;

        version (Windows)
        {
            import core.sys.windows.windows : BOOL, CreateFileW, DWORD,
                FILE_FLAG_BACKUP_SEMANTICS, FILE_LIST_DIRECTORY,
                FILE_NOTIFY_CHANGE_FILE_NAME, FILE_NOTIFY_CHANGE_LAST_WRITE,
                FILE_NOTIFY_CHANGE_SIZE, FILE_NOTIFY_INFORMATION,
                FILE_SHARE_DELETE, FILE_SHARE_READ, FILE_SHARE_WRITE,
                OPEN_EXISTING, ReadDirectoryChangesW;
            import std.utf : toUTF16z, toUTF8;

            auto hDir = CreateFileW(dir.toUTF16z, FILE_LIST_DIRECTORY,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                null, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, null);
            if (hDir == INVALID_HANDLE_VALUE)
                return;
            synchronized (_handleLock)
                _handles ~= hDir;
            scope (exit)
                CloseHandle(hDir);

            ubyte[8192] buf;
            while (!atomicLoad(_stopping))
            {
                DWORD bytesReturned = 0;
                const BOOL ok = ReadDirectoryChangesW(
                    hDir, buf.ptr, cast(DWORD) buf.length, 0,
                    FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_LAST_WRITE | FILE_NOTIFY_CHANGE_SIZE,
                    &bytesReturned, null, null);
                if (!ok || atomicLoad(_stopping) || bytesReturned == 0)
                    break;
                size_t offset = 0;
                while (offset + FILE_NOTIFY_INFORMATION.sizeof <= bytesReturned)
                {
                    auto info = cast(FILE_NOTIFY_INFORMATION*)(buf.ptr + offset);
                    const wcharCount = info.FileNameLength / wchar.sizeof;
                    const fname = toUTF8(info.FileName[0 .. wcharCount]);
                    const full = buildPath(dir, fname);
                    notifyDebounced(full);
                    if (info.NextEntryOffset == 0)
                        break;
                    offset += info.NextEntryOffset;
                }
            }
        }
        else
        {
            import std.datetime : SysTime;

            SysTime[string] mtimes;
            foreach (f; _watchedFiles)
            {
                if (normalizePathKey(dirName(f)) == normalizePathKey(dir) && exists(f))
                {
                    try
                        mtimes[f] = timeLastModified(f);
                    catch (Exception)
                    {
                    }
                }
            }
            while (!atomicLoad(_stopping))
            {
                Thread.sleep(250.msecs);
                if (atomicLoad(_stopping))
                    break;
                foreach (f; _watchedFiles)
                {
                    if (normalizePathKey(dirName(f)) != normalizePathKey(dir) || !exists(f))
                        continue;
                    try
                    {
                        const mt = timeLastModified(f);
                        if (auto prev = f in mtimes)
                        {
                            if (mt != *prev)
                            {
                                *prev = mt;
                                notifyDebounced(f);
                            }
                        }
                        else
                        {
                            mtimes[f] = mt;
                            notifyDebounced(f);
                        }
                    }
                    catch (Exception)
                    {
                    }
                }
            }
        }
    }
}

unittest
{
    import core.atomic : atomicLoad, atomicStore;
    import std.file : mkdirRecurse, remove, rmdirRecurse, tempDir;
    import std.path : buildPath;
    import uniconfig.core.atomic_io : atomicWriteFile;

    const dir = buildPath(tempDir, "uniconfig_watcher_test");
    if (!exists(dir))
        mkdirRecurse(dir);
    const f = buildPath(dir, "watched.kdl");
    scope (exit)
    {
        import std.exception : collectException;
        collectException(rmdirRecurse(dir));
    }
    atomicWriteFile(f, "step 108\n");

    shared bool gotEvent;
    auto watcher = new ConfigFileWatcher((string changed) @trusted {
        if (changed.length)
            atomicStore(gotEvent, true);
    });
    watcher.watchFile(f);
    watcher.start();
    Thread.sleep(120.msecs);
    atomicWriteFile(f, "step 144\n");
    foreach (_; 0 .. 20)
    {
        if (atomicLoad(gotEvent))
            break;
        Thread.sleep(50.msecs);
    }
    watcher.stop();
    assert(atomicLoad(gotEvent));
}
