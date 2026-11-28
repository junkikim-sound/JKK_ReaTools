// Loads reaper_jkk_sqlite-x64.dll (macOS: reaper_jkk_sqlite.dylib) like
// REAPER does and drives the vararg API.
//   Windows: test\out\test_ext.exe <dll> <scratch.sqlite3>
//   macOS  : test/out/test_ext <dylib> <scratch.sqlite3>   (see build_macos.sh)
#ifdef _WIN32
#include <windows.h>
typedef HWND JKK_HWND;
typedef HINSTANCE JKK_HINSTANCE;
#define JKK_LOAD(p) LoadLibraryA(p)
#define JKK_SYM(m, n) GetProcAddress((HMODULE)(m), n)
#define JKK_LOAD_ERROR() ((unsigned long)GetLastError())
#define JKK_DELETE(p) DeleteFileA(p)
#else
#include <dlfcn.h>
#include <unistd.h>
typedef void* JKK_HWND;
typedef void* JKK_HINSTANCE;
#define JKK_LOAD(p) dlopen(p, RTLD_NOW | RTLD_LOCAL)
#define JKK_SYM(m, n) dlsym(m, n)
#define JKK_LOAD_ERROR() 0ul
#define JKK_DELETE(p) unlink(p)
#endif
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <map>
#include <chrono>
#include <thread>

struct reaper_plugin_info_t {
  int caller_version; JKK_HWND hwnd_main;
  int (*Register)(const char*, void*);
  void* (*GetFunc)(const char*);
};
typedef void* (*vararg_t)(void**, int);
static std::map<std::string, void*> g_reg;
static int Register(const char* name, void* p) { g_reg[name] = p; return 1; }

static char* g_buf = nullptr; static int g_sz = 0;
static bool fake_realloc(char** ptr, int* sz, int n) {
  if (*ptr != g_buf) return false;
  g_buf = (char*)realloc(g_buf, n); g_sz = n; *ptr = g_buf; *sz = n; return true;
}
static void* GetFunc(const char* name) { return strcmp(name, "realloc_cmd_ptr") == 0 ? (void*)fake_realloc : nullptr; }

static int fails = 0;
#define CHECK(c, msg) do { if (!(c)) { printf("FAIL: %s\n", msg); fails++; } else printf("ok: %s\n", msg); } while (0)

static void* call(const char* fn, std::initializer_list<void*> args) {
  vararg_t f = (vararg_t)g_reg[std::string("APIvararg_") + fn];
  if (!f) { printf("missing %s\n", fn); exit(2); }
  void* a[8]; int n = 0; for (void* v : args) a[n++] = v;
  return f(a, n);
}
#define I(x) ((void*)(intptr_t)(x))
static int work_status(int db) {
  for (int i = 0; i < 3000; ++i) {
    int status = (int)(intptr_t)call("JKK_SQLite_WorkPoll", {I(db)});
    if (status != 0) return status;
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
  return 0;
}
static std::string step(int st, int max) {
  g_sz = 4; g_buf = (char*)malloc(g_sz); g_buf[0] = 0;
  call("JKK_SQLite_Step", {I(st), I(max), g_buf, I(g_sz)});
  std::string s(g_buf); free(g_buf); g_buf = nullptr; return s;
}

int main(int argc, char** argv) {
  void* m = (void*)JKK_LOAD(argv[1]);
  if (!m) { printf("load failed %lu\n", JKK_LOAD_ERROR()); return 1; }
  auto entry = (int(*)(JKK_HINSTANCE, reaper_plugin_info_t*))JKK_SYM(m, "ReaperPluginEntry");
  reaper_plugin_info_t rec{0x20E, nullptr, Register, GetFunc};
  CHECK(entry((JKK_HINSTANCE)m, &rec) == 1, "plugin entry");
  printf("version: %s\n", (const char*)call("JKK_SQLite_Version", {}));
  CHECK(g_reg.count("APIdef_JKK_SQLite_Step") == 1, "Step registered");

  const char* path = argv[2];
  JKK_DELETE(path);
  int db = (int)(intptr_t)call("JKK_SQLite_Open", {(void*)path, I(0)});
  CHECK(db == 0, "open without create flag fails for a missing file");
  printf("  open error: %s\n", (const char*)call("JKK_SQLite_Error", {I(0)}));
  db = (int)(intptr_t)call("JKK_SQLite_Open", {(void*)path, I(2)});
  CHECK(db > 0, "open with create");
  CHECK(call("JKK_SQLite_Exec", {I(db), (void*)"PRAGMA journal_mode=WAL; CREATE TABLE t(id INTEGER PRIMARY KEY, name TEXT, v REAL, b BLOB);"}) != 0, "exec schema");
  CHECK(call("JKK_SQLite_Exec", {I(db), (void*)"CREATE TABLE broken("}) == 0, "exec syntax error fails");
  printf("  exec error: %s\n", (const char*)call("JKK_SQLite_Error", {I(db)}));

  int ins = (int)(intptr_t)call("JKK_SQLite_Prepare", {I(db), (void*)"INSERT INTO t(id,name,v,b) VALUES(?,?,?,?)"});
  CHECK(ins > 0, "prepare insert");
  CHECK(call("JKK_SQLite_Prepare", {I(db), (void*)"SELECT 1; SELECT 2"}) == 0, "prepare rejects multiple statements");
  // rows: unicode text, NUL-containing text via x, blob via b, null, real
  std::string korean = "\xED\x95\x9C\xEA\xB8\x80 metal"; // "한글 metal"
  std::string rows = "i1;t" + std::to_string(korean.size()) + ":" + korean + "r1.5;b4:00ff" +
                     "i2;x6:610062n" + "n" +
                     "i3;t0:i7;n";
  int r = (int)(intptr_t)call("JKK_SQLite_Run", {I(ins), (void*)rows.c_str()});
  CHECK(r == 3, "run batch of 3 rows");
  r = (int)(intptr_t)call("JKK_SQLite_Run", {I(ins), (void*)"i1;t1:an"});
  CHECK(r == -1, "batch with too few values fails");
  printf("  run error: %s\n", (const char*)call("JKK_SQLite_Error", {I(db)}));
  r = (int)(intptr_t)call("JKK_SQLite_Run", {I(ins), (void*)"i1;t1:annn"});
  CHECK(r == -1, "duplicate primary key fails");
  printf("  run error: %s\n", (const char*)call("JKK_SQLite_Error", {I(db)}));

  int sel = (int)(intptr_t)call("JKK_SQLite_Prepare", {I(db), (void*)"SELECT id,name,v,b FROM t WHERE id >= ? ORDER BY id"});
  CHECK(call("JKK_SQLite_Bind", {I(sel), (void*)"i1;"}) != 0, "bind select");
  std::string a = step(sel, 2), b = step(sel, 2);
  printf("  page1: %s\n  page2: %s\n", a.c_str(), b.c_str());
  CHECK(a.back() == 'M' && b.back() == 'D', "paging M then D");
  CHECK(a.find("t" + std::to_string(korean.size()) + ":" + korean) != std::string::npos, "unicode round trip");
  CHECK(a.find("x6:610062") != std::string::npos, "NUL text comes back hex");
  // re-step after done restarts the statement with the same bindings
  std::string c = step(sel, 10);
  CHECK(c.rfind("c4;i1;", 0) == 0 && c.back() == 'D', "step after done restarts");

  // big result to exercise realloc
  call("JKK_SQLite_Exec", {I(db), (void*)"BEGIN"});
  std::string many;
  for (int i = 100; i < 20100; i++) many += "i" + std::to_string(i) + ";t12:name_payloadnn";
  DWORD t0 = GetTickCount();
  r = (int)(intptr_t)call("JKK_SQLite_Run", {I(ins), (void*)many.c_str()});
  call("JKK_SQLite_Exec", {I(db), (void*)"COMMIT"});
  CHECK(r == 20000, "run 20000 rows");
  printf("  20000 inserts: %lu ms\n", GetTickCount() - t0);
  int all = (int)(intptr_t)call("JKK_SQLite_Prepare", {I(db), (void*)"SELECT id,name FROM t"});
  std::string big = step(all, 100000);
  CHECK(big.size() > 300000 && big.back() == 'D', "large result realloc");

  int bad = (int)(intptr_t)call("JKK_SQLite_Prepare", {I(db), (void*)"SELECT * FROM missing_table"});
  CHECK(bad == 0, "prepare missing table fails");
  printf("  prepare error: %s\n", (const char*)call("JKK_SQLite_Error", {I(db)}));

  std::string bpath = std::string(path) + ".bak";
  JKK_DELETE(bpath.c_str());
  CHECK(call("JKK_SQLite_Backup", {I(db), (void*)bpath.c_str()}) != 0, "online backup");
  int bdb = (int)(intptr_t)call("JKK_SQLite_Open", {(void*)bpath.c_str(), I(1)});
  int cnt = (int)(intptr_t)call("JKK_SQLite_Prepare", {I(bdb), (void*)"SELECT count(*) FROM t"});
  std::string cs = step(cnt, 10);
  printf("  backup count: %s\n", cs.c_str());
  CHECK(cs == "c1;i20003;D", "backup has all rows");
  CHECK(call("JKK_SQLite_Exec", {I(bdb), (void*)"DELETE FROM t"}) == 0, "read-only handle refuses writes");

  printf("handles before close: %d\n", (int)(intptr_t)call("JKK_SQLite_OpenHandles", {}));
  CHECK(call("JKK_SQLite_Close", {I(db)}) != 0, "close db");
  CHECK(call("JKK_SQLite_Close", {I(bdb)}) != 0, "close backup db");
  CHECK((int)(intptr_t)call("JKK_SQLite_OpenHandles", {}) == 0, "no leaked handles");
  CHECK(call("JKK_SQLite_Close", {I(db)}) == 0, "double close is harmless");
  std::string inv = step(sel, 1);
  CHECK(inv.find("E24:invalid statement handle") != std::string::npos, "stale statement handle reports error");
  db = (int)(intptr_t)call("JKK_SQLite_Open", {(void*)path, I(1)});
  CHECK(call("JKK_SQLite_WorkStart", {I(db), (void*)"CREATE TEMP TABLE background(value);", (void*)""}) != 0, "start work on read-only connection");
  CHECK(work_status(db) == 1, "background schema completes");
  CHECK(call("JKK_SQLite_WorkStart", {I(db), (void*)"INSERT INTO background VALUES(?); CREATE INDEX temp.background_value ON background(value);", (void*)"i42;"}) != 0, "background work accepts parameters and following SQL");
  CHECK(work_status(db) == 1, "background parameterized insert completes");
  CHECK(call("JKK_SQLite_WorkStart", {I(db), (void*)"WITH RECURSIVE r(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM r WHERE i<100000000) SELECT sum(i) FROM r;", (void*)""}) != 0, "start cancellable background scan");
  std::this_thread::sleep_for(std::chrono::milliseconds(5));
  call("JKK_SQLite_WorkCancel", {I(db)});
  CHECK(work_status(db) == -2, "background scan interrupts");
  int after = (int)(intptr_t)call("JKK_SQLite_Prepare", {I(db), (void*)"SELECT value FROM background"});
  CHECK(after != 0 && step(after, 2) == "c1;i42;D", "connection and staged rows survive cancellation");
  CHECK(call("JKK_SQLite_Close", {I(db)}) != 0, "close worker connection");
  entry((JKK_HINSTANCE)m, nullptr);
  printf(fails ? "\n%d FAILURES\n" : "\nALL PASSED\n", fails);
  return fails ? 1 : 0;
}
