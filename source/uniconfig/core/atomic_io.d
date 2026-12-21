/**
 * Crash-safe atomic file writes with OS advisory locking and optional CAS hash verification.
 *
 * Guarantees that concurrent writers (UniConfig UI, Vibrato Settings, FreeCLI CLI, agents)
 * never truncate or silently clobber each other's config files.
 */
module uniconfig.core.atomic_io;

import std.conv : to;
import std.digest.sha : sha256Of, toHexString;
import std.exception : enforce;
import std.file : exists, mkdirRecurse, read, remove, write;
import std.path : dirName;
import std.process : thisProcessID;
import std.string : toLower;

/// Thrown when `expectedSha256` does not match the on-disk file contents during an atomic write.
class ConfigConflictException : Exception
{
    string filePath;
    string expectedHash;
    string actualHash;

    this(string filePath, string expectedHash, string actualHash,
        string file = __FILE__, size_t line = __LINE__) @safe pure
    {
        this.filePath = filePath;
        this.expectedHash = expectedHash;
        this.actualHash = actualHash;
        super("Config conflict on " ~ filePath ~ ": file changed externally (expected "
            ~ expectedHash ~ ", got " ~ actualHash ~ ")", file, line);
    }
}

/// Lowercase SHA-256 hex digest of `content`.
string sha256Hex(const(void)[] content) @safe pure
{
    return toHexString(sha256Of(cast(const(ubyte)[]) content)).idup.toLower;
}

/// Lowercase SHA-256 hex digest of an existing file (empty string if missing).
string sha256File(string path) @trusted
{
    if (!exists(path))
        return "";
    return sha256Hex(read(path));
}

version (Posix)
{
    version (linux)
    {
        import core.sys.linux.sys.file : flock, LOCK_EX, LOCK_UN;
    }
    else
    {
        private extern (C) int flock(int fd, int operation) @trusted nothrow @nogc;
        private enum int LOCK_EX = 0x02;
        private enum int LOCK_UN = 0x08;
    }
}

private struct FileLockGuard
{
    version (Windows)
    {
        import core.sys.windows.windows : CloseHandle, CreateFileW, DWORD,
            FILE_ATTRIBUTE_NORMAL, FILE_SHARE_READ, FILE_SHARE_WRITE,
            GENERIC_READ, GENERIC_WRITE, INVALID_HANDLE_VALUE, HANDLE,
            LockFileEx, OPEN_ALWAYS, OVERLAPPED, UnlockFileEx;
        import std.utf : toUTF16z;

        enum DWORD LOCKFILE_EXCLUSIVE_LOCK_ = 0x00000002;
        HANDLE h = INVALID_HANDLE_VALUE;
        bool locked;

        bool acquire(string lockPath) @trusted nothrow
        {
            try
            {
                h = CreateFileW(lockPath.toUTF16z, GENERIC_READ | GENERIC_WRITE,
                    FILE_SHARE_READ | FILE_SHARE_WRITE, null, OPEN_ALWAYS,
                    FILE_ATTRIBUTE_NORMAL, null);
                if (h == INVALID_HANDLE_VALUE)
                    return false;
                OVERLAPPED ov;
                if (LockFileEx(h, LOCKFILE_EXCLUSIVE_LOCK_, 0, 1, 0, &ov))
                {
                    locked = true;
                    return true;
                }
                CloseHandle(h);
                h = INVALID_HANDLE_VALUE;
            }
            catch (Exception)
            {
                if (h != INVALID_HANDLE_VALUE)
                {
                    CloseHandle(h);
                    h = INVALID_HANDLE_VALUE;
                }
            }
            return false;
        }

        void release() @trusted nothrow
        {
            if (h != INVALID_HANDLE_VALUE)
            {
                if (locked)
                {
                    OVERLAPPED ov;
                    UnlockFileEx(h, 0, 1, 0, &ov);
                    locked = false;
                }
                CloseHandle(h);
                h = INVALID_HANDLE_VALUE;
            }
        }
    }
    else version (Posix)
    {
        import core.stdc.errno : EINTR, errno;
        import core.sys.posix.fcntl : O_CREAT, O_RDWR, open;
        import core.sys.posix.unistd : close;
        import std.string : toStringz;

        int fd = -1;
        bool locked;

        bool acquire(string lockPath) @trusted nothrow
        {
            try
            {
                fd = open(lockPath.toStringz, O_CREAT | O_RDWR, 0x1A4); // 0644
                if (fd < 0)
                    return false;
                int rc;
                do
                {
                    rc = flock(fd, LOCK_EX);
                }
                while (rc == -1 && errno == EINTR);
                if (rc == 0)
                {
                    locked = true;
                    return true;
                }
                close(fd);
                fd = -1;
            }
            catch (Exception)
            {
                if (fd >= 0)
                {
                    close(fd);
                    fd = -1;
                }
            }
            return false;
        }

        void release() @trusted nothrow
        {
            if (fd >= 0)
            {
                if (locked)
                {
                    int rc;
                    do
                    {
                        rc = flock(fd, LOCK_UN);
                    }
                    while (rc == -1 && errno == EINTR);
                    locked = false;
                }
                close(fd);
                fd = -1;
            }
        }
    }
    else
    {
        bool acquire(string lockPath) @safe nothrow
        {
            return false;
        }

        void release() @safe nothrow
        {
        }
    }

    ~this() @trusted nothrow
    {
        release();
    }
}

private void atomicReplace(string tmpPath, string dstPath) @trusted
{
    version (Windows)
    {
        import core.sys.windows.windows : DWORD, GetLastError, MoveFileExW;
        import std.utf : toUTF16z;

        enum DWORD MOVEFILE_REPLACE_EXISTING_ = 0x00000001;
        enum DWORD MOVEFILE_WRITE_THROUGH_ = 0x00000008;
        if (!MoveFileExW(tmpPath.toUTF16z, dstPath.toUTF16z,
                MOVEFILE_REPLACE_EXISTING_ | MOVEFILE_WRITE_THROUGH_))
        {
            enforce(false, "atomicReplace failed on " ~ dstPath ~ " (win32 error "
                ~ to!string(GetLastError()) ~ ")");
        }
    }
    else
    {
        import std.file : rename;
        rename(tmpPath, dstPath);
    }
}

/// Atomically write UTF-8 `content` to `path` under an OS advisory lock.
/// If `expectedSha256` is non-empty, verifies the existing file matches before replacing.
/// Returns the lowercase SHA-256 hex digest of the newly written file.
string atomicWriteFile(string path, const(char)[] content, string expectedSha256 = null) @trusted
{
    const dir = dirName(path);
    if (dir.length && !exists(dir))
        mkdirRecurse(dir);

    const lockPath = path ~ ".lock";
    FileLockGuard guard;
    guard.acquire(lockPath);
    scope (exit)
        guard.release();

    if (expectedSha256.length)
    {
        const actual = sha256File(path);
        if (actual != expectedSha256.toLower)
            throw new ConfigConflictException(path, expectedSha256.toLower, actual);
    }

    const tmpPath = path ~ ".tmp." ~ to!string(thisProcessID);
    scope (failure)
    {
        if (exists(tmpPath))
        {
            try
                remove(tmpPath);
            catch (Exception)
            {
            }
        }
    }
    write(tmpPath, content);
    atomicReplace(tmpPath, path);
    return sha256Hex(content);
}

unittest
{
    import std.file : readText, tempDir;
    import std.path : buildPath;

    const p = buildPath(tempDir, "uniconfig_atomic_test.txt");
    scope (exit)
    {
        if (exists(p)) remove(p);
        if (exists(p ~ ".lock")) remove(p ~ ".lock");
    }

    const h1 = atomicWriteFile(p, "alpha = 1\n");
    assert(readText(p) == "alpha = 1\n");
    assert(sha256File(p) == h1);

    const h2 = atomicWriteFile(p, "alpha = 2\n", h1);
    assert(readText(p) == "alpha = 2\n");
    assert(h2 != h1);

    bool threwConflict;
    try
        atomicWriteFile(p, "alpha = 3\n", h1);
    catch (ConfigConflictException)
        threwConflict = true;
    assert(threwConflict);
    assert(readText(p) == "alpha = 2\n");
}
