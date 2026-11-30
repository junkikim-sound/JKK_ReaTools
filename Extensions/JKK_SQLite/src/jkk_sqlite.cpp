// =====================================================================
// reaper_jkk_sqlite  (Windows x64; macOS source-ready, see build_macos.sh)
//
// A small REAPER extension that gives ReaScript (Lua) a real SQLite engine,
// in-process, without Python or helper processes. Used by JKK Media Browser
// as its database engine.
//
// SQLite source:
//   default build  : Windows' built-in winsqlite3.dll (Windows 10+).
//   JKK_SQLITE_AMALGAMATION defined : sqlite3.c compiled into this DLL
//                                     (required on macOS / other POSIX).
//
// All strings are UTF-8. Handles are small positive integers (0 = failure).
//
// Value packing (used for parameters in and rows out; no NUL bytes inside):
//   n                 NULL
//   i<digits>;        integer (64-bit)
//   r<number>;        real (%.17g)
//   t<len>:<bytes>    text (len = byte length)
//   x<len>:<hex>      blob, or text that contains a NUL byte (hex encoded)
//
// Step output:  c<ncols>;  <values, row-major>  then one terminator:
//   D                 statement finished (no more rows)
//   M                 more rows are available (call Step again)
//   E<len>:<message>  error
// =====================================================================
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#define JKK_EXPORT extern "C" __declspec(dllexport)
typedef HINSTANCE JKK_HINSTANCE;
typedef HWND JKK_HWND;
#else
// macOS / POSIX: REAPER_PLUGIN_HINSTANCE and HWND are opaque pointers there.
#define JKK_EXPORT extern "C" __attribute__((visibility("default")))
typedef void* JKK_HINSTANCE;
typedef void* JKK_HWND;
#endif
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <string>
#include <map>
#include <cerrno>
#include <cstdint>
#include <atomic>
#include <memory>
#include <thread>

#ifdef JKK_SQLITE_AMALGAMATION
#include "sqlite3.h"
#elif !defined(_WIN32)
#error "Build with -DJKK_SQLITE_AMALGAMATION and src/sqlite3.c on this platform"
#else
#include <winsqlite/winsqlite3.h>
#pragma comment(lib, "winsqlite3.lib")
#endif

#define REAPER_PLUGIN_VERSION 0x20E
struct reaper_plugin_info_t {
    int caller_version;
    JKK_HWND hwnd_main;
    int (*Register)(const char* name, void* infostruct);
    void* (*GetFunc)(const char* name);
};

static const char* kVersion = "1.0.0";
static bool (*realloc_cmd_ptr)(char** ptr, int* ptr_size, int new_size) = nullptr;

// ---- handle tables --------------------------------------------------------
struct Work {
    std::thread thread;
    std::atomic<bool> cancel{false};
    std::atomic<int> status{0};
    std::string error;
};
struct Db {
    sqlite3* db = nullptr;
    std::string error;
    std::unique_ptr<Work> work;
};
struct Stmt {
    sqlite3_stmt* st = nullptr;
    int db = 0;
    bool done = false; // last step returned DONE / ERROR (needs reset before reuse)
};
static std::map<int, Db> g_dbs;
static std::map<int, Stmt> g_stmts;
static int g_next_db = 1, g_next_stmt = 1;
static std::string g_open_error;
static std::string g_version_buf;
static std::string g_error_buf;

static Db* GetDb(int h) {
    auto it = g_dbs.find(h);
    return it == g_dbs.end() ? nullptr : &it->second;
}
static Stmt* GetStmt(int h) {
    auto it = g_stmts.find(h);
    return it == g_stmts.end() ? nullptr : &it->second;
}
static void SetDbError(int h, const char* msg) {
    if (Db* d = GetDb(h)) d->error = msg ? msg : "";
}
static void SetDbErrorFromSqlite(int h) {
    if (Db* d = GetDb(h)) d->error = d->db ? sqlite3_errmsg(d->db) : "database is closed";
}

// ---- packing ----------------------------------------------------------------
static const char kHex[] = "0123456789abcdef";

static void PackBytes(std::string& out, char tag, const unsigned char* p, int n) {
    if (tag == 't' && p && memchr(p, 0, (size_t)n)) tag = 'x';
    char head[32];
    if (tag == 'x') {
        snprintf(head, sizeof head, "x%d:", n * 2);
        out += head;
        for (int i = 0; i < n; i++) { out += kHex[p[i] >> 4]; out += kHex[p[i] & 15]; }
    } else {
        snprintf(head, sizeof head, "t%d:", n);
        out += head;
        if (n > 0) out.append((const char*)p, (size_t)n);
    }
}

static void PackColumn(std::string& out, sqlite3_stmt* st, int c) {
    char num[64];
    switch (sqlite3_column_type(st, c)) {
    case SQLITE_NULL: out += 'n'; break;
    case SQLITE_INTEGER:
        snprintf(num, sizeof num, "i%lld;", (long long)sqlite3_column_int64(st, c));
        out += num; break;
    case SQLITE_FLOAT:
        snprintf(num, sizeof num, "r%.17g;", sqlite3_column_double(st, c));
        out += num; break;
    case SQLITE_BLOB: {
        const void* p = sqlite3_column_blob(st, c);
        PackBytes(out, 'x', (const unsigned char*)p, sqlite3_column_bytes(st, c));
        break; }
    default: {
        const unsigned char* p = sqlite3_column_text(st, c);
        PackBytes(out, 't', p, sqlite3_column_bytes(st, c));
        break; }
    }
}

static int HexVal(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

// Binds one packed value at *pp to parameter idx; advances *pp. Returns false on bad input.
static bool BindOne(sqlite3_stmt* st, int idx, const char** pp, const char* lim, std::string& err) {
    const char* p = *pp;
    char tag = *p++;
    int rc = SQLITE_OK;
    if (tag == 'n') {
        rc = sqlite3_bind_null(st, idx);
    } else if (tag == 'i' || tag == 'r') {
        const char* end = strchr(p, ';');
        if (!end) { err = "bad packed number"; return false; }
        std::string s(p, end);
        if (tag == 'i') rc = sqlite3_bind_int64(st, idx, strtoll(s.c_str(), nullptr, 10));
        else rc = sqlite3_bind_double(st, idx, strtod(s.c_str(), nullptr));
        p = end + 1;
    } else if (tag == 't' || tag == 'x' || tag == 'b') {
        char* colon = nullptr;
        long n = strtol(p, &colon, 10);
        if (!colon || *colon != ':' || n < 0) { err = "bad packed length"; return false; }
        p = colon + 1;
        size_t avail = (size_t)(lim - p);
        if ((size_t)n > avail) { err = "packed value is truncated"; return false; }
        if (tag == 't') {
            rc = sqlite3_bind_text(st, idx, p, (int)n, SQLITE_TRANSIENT);
        } else {
            if (n % 2) { err = "bad hex length"; return false; }
            std::string bytes((size_t)n / 2, '\0');
            for (long i = 0; i < n / 2; i++) {
                int hi = HexVal(p[i * 2]), lo = HexVal(p[i * 2 + 1]);
                if (hi < 0 || lo < 0) { err = "bad hex digit"; return false; }
                bytes[(size_t)i] = (char)(hi * 16 + lo);
            }
            if (tag == 'b') rc = sqlite3_bind_blob(st, idx, bytes.data(), (int)bytes.size(), SQLITE_TRANSIENT);
            else rc = sqlite3_bind_text(st, idx, bytes.data(), (int)bytes.size(), SQLITE_TRANSIENT);
        }
        p += n;
    } else {
        err = std::string("unknown packed tag '") + tag + "'";
        return false;
    }
    if (rc != SQLITE_OK) { err = "bind failed"; return false; }
    *pp = p;
    return true;
}

// Binds one full parameter row from *pp (sqlite3_bind_parameter_count values).
static bool BindRow(sqlite3_stmt* st, const char** pp, const char* lim, std::string& err) {
    int n = sqlite3_bind_parameter_count(st);
    for (int i = 1; i <= n; i++) {
        if (!**pp) { err = "not enough parameter values"; return false; }
        if (!BindOne(st, i, pp, lim, err)) return false;
    }
    return true;
}

// Copies s into a REAPER "NeedBig" output buffer.
static bool CopyOut(char* buf, int buf_sz, const std::string& s) {
    int need = (int)s.size() + 1;
    if (need > buf_sz) {
        if (!realloc_cmd_ptr || !realloc_cmd_ptr(&buf, &buf_sz, need)) return false;
        if (!buf || buf_sz < need) return false;
    }
    memcpy(buf, s.c_str(), (size_t)need);
    return true;
}

// ---- JKK SQL functions ----------------------------------------------------------
// Exact C ports of the Lua text/path rules the browser already uses, so SQL
// filters give the same answers as the Lua engine (Lua "C" locale semantics:
// isspace = space \t \n \v \f \r, lower = ASCII A-Z only).
static inline bool LuaSpace(unsigned char c) {
    return c == ' ' || c == '\t' || c == '\n' || c == '\v' || c == '\f' || c == '\r';
}
static inline unsigned char AsciiLower(unsigned char c) {
    return (c >= 'A' && c <= 'Z') ? (unsigned char)(c + 32) : c;
}

// Indexer.normalize_text: collapse whitespace runs to one space, trim, ASCII lower.
static void fn_norm(sqlite3_context* ctx, int, sqlite3_value** argv) {
    const unsigned char* s = sqlite3_value_text(argv[0]);
    int n = sqlite3_value_bytes(argv[0]);
    if (!s) { sqlite3_result_text(ctx, "", 0, SQLITE_STATIC); return; }
    std::string out;
    out.reserve((size_t)n);
    bool pending_space = false;
    for (int i = 0; i < n; i++) {
        unsigned char c = s[i];
        if (LuaSpace(c)) { pending_space = !out.empty(); continue; }
        if (pending_space) { out += ' '; pending_space = false; }
        out += (char)AsciiLower(c);
    }
    sqlite3_result_text(ctx, out.data(), (int)out.size(), SQLITE_TRANSIENT);
}

// Indexer.normalize_path(path, case_insensitive)
static std::string NormPath(const unsigned char* s, int n, bool ci) {
    std::string out;
    out.reserve((size_t)n + 1);
    bool unc = n >= 2 && s[0] == '\\' && s[1] == '\\';
    bool last_sep = false;
    for (int i = 0; i < n; i++) {
        unsigned char c = s[i];
        if (c == '/' || c == '\\') {
            if (!last_sep) out += '\\';
            last_sep = true;
            continue;
        }
        last_sep = false;
        out += (char)(ci ? AsciiLower(c) : c);
    }
    if (unc) out.insert(out.begin(), '\\');
    return out;
}
static void fn_normpath(sqlite3_context* ctx, int argc, sqlite3_value** argv) {
    const unsigned char* s = sqlite3_value_text(argv[0]);
    int n = sqlite3_value_bytes(argv[0]);
    bool ci = argc < 2 || sqlite3_value_int(argv[1]) != 0;
    std::string out = s ? NormPath(s, n, ci) : std::string();
    sqlite3_result_text(ctx, out.data(), (int)out.size(), SQLITE_TRANSIENT);
}

// BrowserModel path_is_inside(path, folder): case-insensitive normalized prefix.
static void fn_path_inside(sqlite3_context* ctx, int, sqlite3_value** argv) {
    const unsigned char* p = sqlite3_value_text(argv[0]);
    int pn = sqlite3_value_bytes(argv[0]);
    const unsigned char* f = sqlite3_value_text(argv[1]);
    int fn = sqlite3_value_bytes(argv[1]);
    std::string np = p ? NormPath(p, pn, true) : std::string();
    std::string nf = f ? NormPath(f, fn, true) : std::string();
    if (nf.empty() || np == nf) { sqlite3_result_int(ctx, 1); return; }
    if (nf.back() != '\\') nf += '\\';
    sqlite3_result_int(ctx, np.compare(0, nf.size(), nf) == 0 ? 1 : 0);
}

// filelist_parser basename: text after the last / or \; whole path if it ends with one.
static void fn_basename(sqlite3_context* ctx, int, sqlite3_value** argv) {
    const unsigned char* s = sqlite3_value_text(argv[0]);
    int n = sqlite3_value_bytes(argv[0]);
    if (!s) { sqlite3_result_text(ctx, "", 0, SQLITE_STATIC); return; }
    int start = 0;
    for (int i = 0; i < n; i++) if (s[i] == '/' || s[i] == '\\') start = i + 1;
    if (start >= n) start = 0;
    sqlite3_result_text(ctx, (const char*)s + start, n - start, SQLITE_TRANSIENT);
}

// Lua tonumber(text) for strings: integer, float or NULL.
static void fn_tonumber(sqlite3_context* ctx, int, sqlite3_value** argv) {
    int t = sqlite3_value_type(argv[0]);
    if (t == SQLITE_INTEGER || t == SQLITE_FLOAT) { sqlite3_result_value(ctx, argv[0]); return; }
    if (t != SQLITE_TEXT) { sqlite3_result_null(ctx); return; }
    std::string s((const char*)sqlite3_value_text(argv[0]), (size_t)sqlite3_value_bytes(argv[0]));
    if (s.find_first_of("nN") != std::string::npos) { sqlite3_result_null(ctx); return; } // no inf/nan
    size_t a = 0, b = s.size();
    while (a < b && LuaSpace((unsigned char)s[a])) a++;
    while (b > a && LuaSpace((unsigned char)s[b - 1])) b--;
    if (a == b) { sqlite3_result_null(ctx); return; }
    std::string core = s.substr(a, b - a);
    const char* c = core.c_str();
    char* end = nullptr;
    // integer (decimal or 0x hex, wrapping like Lua for hex)
    {
        const char* p = c;
        bool neg = false;
        if (*p == '-' || *p == '+') { neg = *p == '-'; p++; }
        if (p[0] == '0' && (p[1] == 'x' || p[1] == 'X') && p[2]) {
            unsigned long long v = 0; const char* q = p + 2; bool ok = true, any = false;
            for (; *q; q++) {
                int d = (*q >= '0' && *q <= '9') ? *q - '0' : (*q >= 'a' && *q <= 'f') ? *q - 'a' + 10 : (*q >= 'A' && *q <= 'F') ? *q - 'A' + 10 : -1;
                if (d < 0) { ok = false; break; }
                v = v * 16 + (unsigned)d; any = true;
            }
            if (ok && any) { long long r = (long long)v; sqlite3_result_int64(ctx, neg ? -r : r); return; }
        } else {
            bool digits = *p != 0;
            for (const char* q = p; *q; q++) if (*q < '0' || *q > '9') { digits = false; break; }
            if (digits) {
                errno = 0;
                long long v = strtoll(c, &end, 10);
                if (errno == 0 && end && *end == 0) { sqlite3_result_int64(ctx, v); return; }
            }
        }
    }
    double d = strtod(c, &end);
    if (end && *end == 0 && end != c) { sqlite3_result_double(ctx, d); return; }
    sqlite3_result_null(ctx);
}

static void RegisterFunctions(sqlite3* db) {
    const int f = SQLITE_UTF8 | SQLITE_DETERMINISTIC | SQLITE_INNOCUOUS;
    sqlite3_create_function_v2(db, "jkk_norm", 1, f, nullptr, fn_norm, nullptr, nullptr, nullptr);
    sqlite3_create_function_v2(db, "jkk_normpath", 1, f, nullptr, fn_normpath, nullptr, nullptr, nullptr);
    sqlite3_create_function_v2(db, "jkk_normpath", 2, f, nullptr, fn_normpath, nullptr, nullptr, nullptr);
    sqlite3_create_function_v2(db, "jkk_path_inside", 2, f, nullptr, fn_path_inside, nullptr, nullptr, nullptr);
    sqlite3_create_function_v2(db, "jkk_basename", 1, f, nullptr, fn_basename, nullptr, nullptr, nullptr);
    sqlite3_create_function_v2(db, "jkk_tonumber", 1, f, nullptr, fn_tonumber, nullptr, nullptr, nullptr);
}

// ---- API --------------------------------------------------------------------
static const char* SQLiteVersion() {
    sqlite3* db = nullptr;
    int fts5 = 0, trigram = 0;
    if (sqlite3_open_v2(":memory:", &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nullptr) == SQLITE_OK) {
        fts5 = sqlite3_exec(db, "CREATE VIRTUAL TABLE temp.p USING fts5(a);", nullptr, nullptr, nullptr) == SQLITE_OK;
        trigram = sqlite3_exec(db, "CREATE VIRTUAL TABLE temp.q USING fts5(a, tokenize='trigram');", nullptr, nullptr, nullptr) == SQLITE_OK;
    }
    if (db) sqlite3_close(db);
    char buf[256];
    snprintf(buf, sizeof buf, "ext=%s;sqlite=%s;fts5=%d;trigram=%d;source=%s",
        kVersion, sqlite3_libversion(), fts5, trigram,
#ifdef JKK_SQLITE_AMALGAMATION
        "embedded"
#else
        "winsqlite3"
#endif
    );
    g_version_buf = buf;
    return g_version_buf.c_str();
}

// flags: 1 = read only, 2 = create if missing
static int SQLiteOpen(const char* path, int flags) {
    g_open_error.clear();
    if (!path || !*path) { g_open_error = "empty path"; return 0; }
    int of = (flags & 1) ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE;
    if (!(flags & 1) && (flags & 2)) of |= SQLITE_OPEN_CREATE;
    of |= SQLITE_OPEN_FULLMUTEX;
    sqlite3* db = nullptr;
    int rc = sqlite3_open_v2(path, &db, of, nullptr);
    if (rc != SQLITE_OK) {
        g_open_error = db ? sqlite3_errmsg(db) : "open failed";
        if (db) sqlite3_close(db);
        return 0;
    }
    sqlite3_busy_timeout(db, 3000);
    sqlite3_extended_result_codes(db, 1);
    RegisterFunctions(db);
    int h = g_next_db++;
    g_dbs[h].db = db;
    return h;
}

static bool SQLiteClose(int h) {
    Db* d = GetDb(h);
    if (!d) return false;
    if (d->work) {
        d->work->cancel = true;
        sqlite3_interrupt(d->db);
        d->work->thread.join();
        d->work.reset();
    }
    for (auto it = g_stmts.begin(); it != g_stmts.end();) {
        if (it->second.db == h) { sqlite3_finalize(it->second.st); it = g_stmts.erase(it); }
        else ++it;
    }
    int rc = sqlite3_close(d->db);
    if (rc != SQLITE_OK) { d->error = sqlite3_errmsg(d->db); return false; }
    g_dbs.erase(h);
    return true;
}

static const char* SQLiteError(int h) {
    if (h == 0) g_error_buf = g_open_error;
    else if (Db* d = GetDb(h)) g_error_buf = d->error;
    else g_error_buf = "invalid database handle";
    return g_error_buf.c_str();
}

static bool SQLiteExec(int h, const char* sql) {
    Db* d = GetDb(h);
    if (!d || d->work) return false;
    char* err = nullptr;
    int rc = sqlite3_exec(d->db, sql ? sql : "", nullptr, nullptr, &err);
    if (rc != SQLITE_OK) {
        d->error = err ? err : sqlite3_errmsg(d->db);
        sqlite3_free(err);
        return false;
    }
    d->error.clear();
    return true;
}

static int SQLitePrepare(int h, const char* sql) {
    Db* d = GetDb(h);
    if (!d || d->work) return 0;
    sqlite3_stmt* st = nullptr;
    const char* tail = nullptr;
    int rc = sqlite3_prepare_v3(d->db, sql ? sql : "", -1, SQLITE_PREPARE_PERSISTENT, &st, &tail);
    if (rc != SQLITE_OK || !st) {
        d->error = rc != SQLITE_OK ? sqlite3_errmsg(d->db) : "empty statement";
        if (st) sqlite3_finalize(st);
        return 0;
    }
    if (tail) { while (*tail == ' ' || *tail == '\t' || *tail == '\r' || *tail == '\n' || *tail == ';') tail++; }
    if (tail && *tail) {
        sqlite3_finalize(st);
        d->error = "Prepare accepts a single statement";
        return 0;
    }
    d->error.clear();
    int sh = g_next_stmt++;
    g_stmts[sh].st = st;
    g_stmts[sh].db = h;
    return sh;
}

static bool SQLiteFinalize(int sh) {
    Stmt* s = GetStmt(sh);
    if (!s || GetDb(s->db)->work) return false;
    sqlite3_finalize(s->st);
    g_stmts.erase(sh);
    return true;
}

// Resets the statement and binds one packed parameter row ("" = no params).
static bool SQLiteBind(int sh, const char* packed) {
    Stmt* s = GetStmt(sh);
    if (!s || GetDb(s->db)->work) return false;
    sqlite3_reset(s->st);
    sqlite3_clear_bindings(s->st);
    s->done = false;
    const char* p = packed ? packed : "";
    std::string err;
    if (!BindRow(s->st, &p, p + strlen(p), err)) { SetDbError(s->db, err.c_str()); return false; }
    return true;
}

// Steps up to max_rows rows and packs them into buf (see header).
static bool SQLiteStep(int sh, int max_rows, char* buf, int buf_sz) {
    Stmt* s = GetStmt(sh);
    std::string out;
    if (!s || GetDb(s->db)->work) {
        out = s ? "c0;E24:statement is unavailable" : "c0;E24:invalid statement handle";
        CopyOut(buf, buf_sz, out);
        return false;
    }
    if (s->done) { sqlite3_reset(s->st); s->done = false; }
    int ncols = sqlite3_column_count(s->st);
    char head[32];
    snprintf(head, sizeof head, "c%d;", ncols);
    out = head;
    if (max_rows <= 0) max_rows = 1;
    bool ok = true;
    int rows = 0;
    for (;;) {
        if (rows >= max_rows) { out += 'M'; break; }
        int rc = sqlite3_step(s->st);
        if (rc == SQLITE_ROW) {
            for (int c = 0; c < ncols; c++) PackColumn(out, s->st, c);
            rows++;
        } else if (rc == SQLITE_DONE) {
            out += 'D';
            s->done = true;
            break;
        } else {
            Db* d = GetDb(s->db);
            std::string msg = d ? sqlite3_errmsg(d->db) : "step failed";
            if (d) d->error = msg;
            char eh[32];
            snprintf(eh, sizeof eh, "E%d:", (int)msg.size());
            out += eh;
            out += msg;
            s->done = true;
            ok = false;
            break;
        }
    }
    if (!CopyOut(buf, buf_sz, out)) {
        SetDbError(s->db, "result buffer allocation failed");
        return false;
    }
    return ok;
}

// Runs a non-SELECT statement once per packed parameter row.
// rows_packed holds N rows back to back (each row = parameter count values).
// Returns the number of rows executed, or -1 on error (see JKK_SQLite_Error).
// Does not open a transaction itself; wrap big batches in BEGIN/COMMIT.
static int SQLiteRun(int sh, const char* rows_packed) {
    Stmt* s = GetStmt(sh);
    if (!s || GetDb(s->db)->work) return -1;
    const char* p = rows_packed ? rows_packed : "";
    const char* lim = p + strlen(p);
    int nparams = sqlite3_bind_parameter_count(s->st);
    int count = 0;
    std::string err;
    do {
        sqlite3_reset(s->st);
        sqlite3_clear_bindings(s->st);
        if (nparams > 0 && !BindRow(s->st, &p, lim, err)) {
            SetDbError(s->db, err.c_str());
            sqlite3_reset(s->st);
            return -1;
        }
        int rc;
        do { rc = sqlite3_step(s->st); } while (rc == SQLITE_ROW);
        if (rc != SQLITE_DONE) {
            SetDbErrorFromSqlite(s->db);
            sqlite3_reset(s->st);
            return -1;
        }
        count++;
    } while (nparams > 0 && *p);
    sqlite3_reset(s->st);
    s->done = false;
    SetDbError(s->db, "");
    return count;
}

static int WorkProgress(void* arg) { return static_cast<Work*>(arg)->cancel ? 1 : 0; }

static bool SQLiteWorkStart(int h, const char* sql, const char* packed) {
    Db* d = GetDb(h);
    if (!d || d->work) return false;
    auto work = std::make_unique<Work>();
    try {
        work->thread = std::thread([db = d->db, job = work.get(),
                                    query = std::string(sql ? sql : ""),
                                    params = std::string(packed ? packed : "")] {
            sqlite3_progress_handler(db, 1000, WorkProgress, job);
            int rc = SQLITE_INTERRUPT;
            if (!job->cancel && params.empty()) {
                rc = sqlite3_exec(db, query.c_str(), nullptr, nullptr, nullptr);
            } else if (!job->cancel) {
                sqlite3_stmt* stmt = nullptr;
                const char* tail = nullptr;
                rc = sqlite3_prepare_v2(db, query.c_str(), -1, &stmt, &tail);
                if (rc == SQLITE_OK && stmt) {
                    const char* p = params.c_str();
                    if (BindRow(stmt, &p, p + params.size(), job->error) && !*p) {
                        do { rc = sqlite3_step(stmt); } while (rc == SQLITE_ROW);
                        if (rc == SQLITE_DONE) rc = SQLITE_OK;
                    } else {
                        if (job->error.empty()) job->error = "unexpected packed parameters";
                        rc = SQLITE_MISUSE;
                    }
                }
                sqlite3_finalize(stmt);
                if (rc == SQLITE_OK && tail && *tail) rc = sqlite3_exec(db, tail, nullptr, nullptr, nullptr);
            }
            if (rc != SQLITE_OK && job->error.empty()) job->error = sqlite3_errmsg(db);
            sqlite3_progress_handler(db, 0, nullptr, nullptr);
            job->status = job->cancel ? -2 : rc == SQLITE_OK ? 1 : -1;
        });
    } catch (...) {
        d->error = "could not start SQLite worker";
        return false;
    }
    d->work = std::move(work);
    return true;
}

static int SQLiteWorkPoll(int h) {
    Db* d = GetDb(h);
    if (!d || !d->work) return -1;
    int status = d->work->status;
    if (!status) return 0;
    d->work->thread.join();
    d->error = d->work->error;
    d->work.reset();
    return status;
}

static void SQLiteWorkCancel(int h) {
    Db* d = GetDb(h);
    if (!d || !d->work) return;
    d->work->cancel = true;
    sqlite3_interrupt(d->db);
}

// Consistent online backup of the "main" database into dest_path.
static bool SQLiteBackup(int h, const char* dest_path) {
    Db* d = GetDb(h);
    if (!d || d->work) return false;
    sqlite3* dest = nullptr;
    if (sqlite3_open_v2(dest_path ? dest_path : "", &dest,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nullptr) != SQLITE_OK) {
        d->error = dest ? sqlite3_errmsg(dest) : "cannot open backup destination";
        if (dest) sqlite3_close(dest);
        return false;
    }
    sqlite3_backup* b = sqlite3_backup_init(dest, "main", d->db, "main");
    if (!b) {
        d->error = sqlite3_errmsg(dest);
        sqlite3_close(dest);
        return false;
    }
    int rc = sqlite3_backup_step(b, -1);
    sqlite3_backup_finish(b);
    bool ok = rc == SQLITE_DONE;
    if (!ok) d->error = sqlite3_errmsg(dest);
    else d->error.clear();
    sqlite3_close(dest);
    return ok;
}

// Number of open statements / databases (diagnostics, leak checks).
static int SQLiteOpenHandles() { return (int)(g_dbs.size() * 100000 + g_stmts.size()); }

// ---- ReaScript glue -----------------------------------------------------------
#define ARG_I(i) ((int)(intptr_t)arglist[i])
#define ARG_S(i) ((const char*)arglist[i])

static void* va_Version(void**, int) { return (void*)SQLiteVersion(); }
static void* va_Open(void** arglist, int n) { return (void*)(intptr_t)(n >= 2 ? SQLiteOpen(ARG_S(0), ARG_I(1)) : 0); }
static void* va_Close(void** arglist, int n) { return (void*)(intptr_t)(n >= 1 && SQLiteClose(ARG_I(0))); }
static void* va_Error(void** arglist, int n) { return (void*)SQLiteError(n >= 1 ? ARG_I(0) : 0); }
static void* va_Exec(void** arglist, int n) { return (void*)(intptr_t)(n >= 2 && SQLiteExec(ARG_I(0), ARG_S(1))); }
static void* va_Prepare(void** arglist, int n) { return (void*)(intptr_t)(n >= 2 ? SQLitePrepare(ARG_I(0), ARG_S(1)) : 0); }
static void* va_Finalize(void** arglist, int n) { return (void*)(intptr_t)(n >= 1 && SQLiteFinalize(ARG_I(0))); }
static void* va_Bind(void** arglist, int n) { return (void*)(intptr_t)(n >= 2 && SQLiteBind(ARG_I(0), ARG_S(1))); }
static void* va_Step(void** arglist, int n) {
    if (n < 4) return (void*)0;
    return (void*)(intptr_t)SQLiteStep(ARG_I(0), ARG_I(1), (char*)arglist[2], ARG_I(3));
}
static void* va_Run(void** arglist, int n) { return (void*)(intptr_t)(n >= 2 ? SQLiteRun(ARG_I(0), ARG_S(1)) : -1); }
static void* va_Backup(void** arglist, int n) { return (void*)(intptr_t)(n >= 2 && SQLiteBackup(ARG_I(0), ARG_S(1))); }
static void* va_OpenHandles(void**, int) { return (void*)(intptr_t)SQLiteOpenHandles(); }
static void* va_WorkStart(void** arglist, int n) { return (void*)(intptr_t)(n >= 3 && SQLiteWorkStart(ARG_I(0), ARG_S(1), ARG_S(2))); }
static void* va_WorkPoll(void** arglist, int n) { return (void*)(intptr_t)(n >= 1 ? SQLiteWorkPoll(ARG_I(0)) : -1); }
static void* va_WorkCancel(void** arglist, int n) { if (n >= 1) SQLiteWorkCancel(ARG_I(0)); return nullptr; }

static void CloseAll() {
    while (!g_dbs.empty()) {
        auto it = g_dbs.begin();
        if (!SQLiteClose(it->first)) {
            sqlite3_close_v2(it->second.db);
            g_dbs.erase(it);
        }
    }
}

static void Reg(reaper_plugin_info_t* rec, const char* name, void* fn, void* va, const char* def) {
    std::string n(name);
    rec->Register(("API_" + n).c_str(), fn);
    rec->Register(("APIvararg_" + n).c_str(), va);
    rec->Register(("APIdef_" + n).c_str(), (void*)def);
}

JKK_EXPORT int ReaperPluginEntry(JKK_HINSTANCE, reaper_plugin_info_t* rec) {
    if (!rec) { CloseAll(); return 0; }
    if (rec->caller_version != REAPER_PLUGIN_VERSION || !rec->Register || !rec->GetFunc) return 0;
    *(void**)&realloc_cmd_ptr = rec->GetFunc("realloc_cmd_ptr");
    if (!realloc_cmd_ptr) return 0;

    Reg(rec, "JKK_SQLite_Version", (void*)SQLiteVersion, (void*)va_Version,
        "const char*\0\0\0Extension and SQLite version info: ext=;sqlite=;fts5=;trigram=;source=");
    Reg(rec, "JKK_SQLite_Open", (void*)SQLiteOpen, (void*)va_Open,
        "int\0const char*,int\0path,flags\0Open a database. flags: 1=read only, 2=create if missing. Returns a handle, 0 on failure (see JKK_SQLite_Error(0)).");
    Reg(rec, "JKK_SQLite_Close", (void*)SQLiteClose, (void*)va_Close,
        "bool\0int\0db\0Close a database and finalize its statements.");
    Reg(rec, "JKK_SQLite_Error", (void*)SQLiteError, (void*)va_Error,
        "const char*\0int\0db\0Last error message for a database handle (0 = last open error).");
    Reg(rec, "JKK_SQLite_Exec", (void*)SQLiteExec, (void*)va_Exec,
        "bool\0int,const char*\0db,sql\0Execute one or more SQL statements without results.");
    Reg(rec, "JKK_SQLite_Prepare", (void*)SQLitePrepare, (void*)va_Prepare,
        "int\0int,const char*\0db,sql\0Prepare a single statement. Returns a statement handle, 0 on failure.");
    Reg(rec, "JKK_SQLite_Finalize", (void*)SQLiteFinalize, (void*)va_Finalize,
        "bool\0int\0stmt\0Finalize a statement.");
    Reg(rec, "JKK_SQLite_Bind", (void*)SQLiteBind, (void*)va_Bind,
        "bool\0int,const char*\0stmt,packed\0Reset the statement and bind one packed parameter row.");
    Reg(rec, "JKK_SQLite_Step", (void*)SQLiteStep, (void*)va_Step,
        "bool\0int,int,char*,int\0stmt,maxRows,bufOutNeedBig,bufOutNeedBig_sz\0Step up to maxRows rows; returns packed rows.");
    Reg(rec, "JKK_SQLite_Run", (void*)SQLiteRun, (void*)va_Run,
        "int\0int,const char*\0stmt,packedRows\0Execute a statement once per packed parameter row. Returns rows executed or -1.");
    Reg(rec, "JKK_SQLite_Backup", (void*)SQLiteBackup, (void*)va_Backup,
        "bool\0int,const char*\0db,destPath\0Consistent online backup of the database to destPath.");
    Reg(rec, "JKK_SQLite_OpenHandles", (void*)SQLiteOpenHandles, (void*)va_OpenHandles,
        "int\0\0\0Diagnostics: open databases * 100000 + open statements.");
    Reg(rec, "JKK_SQLite_WorkStart", (void*)SQLiteWorkStart, (void*)va_WorkStart,
        "bool\0int,const char*,const char*\0db,sql,packed\0Run SQL without returning rows on a dedicated connection.");
    Reg(rec, "JKK_SQLite_WorkPoll", (void*)SQLiteWorkPoll, (void*)va_WorkPoll,
        "int\0int\0db\0Collect worker status: 0 pending, 1 done, -1 error, -2 cancelled.");
    Reg(rec, "JKK_SQLite_WorkCancel", (void*)SQLiteWorkCancel, (void*)va_WorkCancel,
        "void\0int\0db\0Interrupt SQL on the worker connection.");
    return 1;
}
