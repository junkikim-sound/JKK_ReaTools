// =====================================================================
// reaper_jkk_filedrag  (Windows only)
//
// A tiny REAPER extension that lets ReaScript start a REAL operating-system
// file drag, exactly like dragging files out of Windows Explorer. The drop
// target can be REAPER's arrange view, a plugin window (Kontakt, Phase Plant,
// samplers...), Explorer, or any other application that accepts files.
//
// ReaScript API (registered on load):
//   boolean JKK_StartFileDrag(string paths)
//     paths : one or more absolute file paths separated by "\n"
//     return: true if the files were dropped somewhere, false if the drag
//             was cancelled (Esc / dropped on nothing) or failed.
//   string  JKK_FileDrag_Version()
//
// Call it while the left mouse button is still held (i.e. from a drag
// gesture). The call is modal: it returns when the mouse button is released.
// =====================================================================
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <ole2.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <string>
#include <vector>

#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "shell32.lib")

// ---- minimal REAPER plugin interface (subset of reaper_plugin.h) ----------
#define REAPER_PLUGIN_VERSION 0x20E
struct reaper_plugin_info_t {
    int caller_version;
    HWND hwnd_main;
    int (*Register)(const char* name, void* infostruct);
    void* (*GetFunc)(const char* name);
};

static const char* kVersion = "1.0.0";
static HWND g_main_hwnd = nullptr;

// UTF-8 -> UTF-16
static std::wstring Widen(const std::string& s) {
    if (s.empty()) return std::wstring();
    int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0);
    std::wstring w(n, L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), &w[0], n);
    return w;
}

static std::vector<std::wstring> SplitPaths(const char* paths) {
    std::vector<std::wstring> out;
    if (!paths) return out;
    std::string all(paths), cur;
    for (char c : all) {
        if (c == '\n' || c == '\r') {
            if (!cur.empty()) out.push_back(Widen(cur));
            cur.clear();
        } else {
            cur.push_back(c);
        }
    }
    if (!cur.empty()) out.push_back(Widen(cur));
    // Windows APIs want backslashes.
    for (auto& p : out)
        for (auto& ch : p) if (ch == L'/') ch = L'\\';
    return out;
}

// Builds the same IDataObject Explorer uses for these files (CF_HDROP,
// shell ID lists, file names...), so every drop target understands it.
static IDataObject* CreateFileDataObject(const std::vector<std::wstring>& files) {
    std::vector<PIDLIST_ABSOLUTE> pidls;
    for (const auto& f : files) {
        if (GetFileAttributesW(f.c_str()) == INVALID_FILE_ATTRIBUTES) continue; // skip missing files
        PIDLIST_ABSOLUTE pidl = ILCreateFromPathW(f.c_str());
        if (pidl) pidls.push_back(pidl);
    }
    IDataObject* data = nullptr;
    if (!pidls.empty()) {
        IShellItemArray* items = nullptr;
        if (SUCCEEDED(SHCreateShellItemArrayFromIDLists((UINT)pidls.size(),
                (PCIDLIST_ABSOLUTE_ARRAY)pidls.data(), &items)) && items) {
            items->BindToHandler(nullptr, BHID_DataObject, IID_PPV_ARGS(&data));
            items->Release();
        }
    }
    for (auto p : pidls) ILFree(p);
    return data;
}

static bool StartFileDrag(const char* paths) {
    std::vector<std::wstring> files = SplitPaths(paths);
    if (files.empty()) return false;
    // REAPER's main thread already initializes OLE (it accepts file drops);
    // OleInitialize is reference counted, so this is safe either way.
    HRESULT ole = OleInitialize(nullptr);
    bool dropped = false;
    IDataObject* data = CreateFileDataObject(files);
    if (data) {
        DWORD effect = DROPEFFECT_NONE;
        // SHDoDragDrop supplies the standard drop source and the Explorer
        // style drag image. It returns once the mouse button is released.
        HRESULT hr = SHDoDragDrop(g_main_hwnd, data, nullptr,
            DROPEFFECT_COPY | DROPEFFECT_LINK, &effect);
        dropped = (hr == DRAGDROP_S_DROP) && effect != DROPEFFECT_NONE;
        data->Release();
    }
    if (SUCCEEDED(ole)) OleUninitialize();
    return dropped;
}

static const char* FileDragVersion() { return kVersion; }

// ---- ReaScript glue -------------------------------------------------------
static void* vararg_StartFileDrag(void** arglist, int numparms) {
    const char* paths = numparms > 0 ? (const char*)arglist[0] : nullptr;
    return (void*)(INT_PTR)(StartFileDrag(paths) ? 1 : 0);
}
static void* vararg_Version(void** /*arglist*/, int /*numparms*/) {
    return (void*)FileDragVersion();
}

extern "C" __declspec(dllexport) int ReaperPluginEntry(HINSTANCE /*hInstance*/, reaper_plugin_info_t* rec) {
    if (!rec) return 0; // unloading: nothing to free
    if (rec->caller_version != REAPER_PLUGIN_VERSION || !rec->Register) return 0;
    g_main_hwnd = rec->hwnd_main;

    rec->Register("API_JKK_StartFileDrag", (void*)StartFileDrag);
    rec->Register("APIvararg_JKK_StartFileDrag", (void*)vararg_StartFileDrag);
    rec->Register("APIdef_JKK_StartFileDrag", (void*)
        "bool\0const char*\0paths\0"
        "Start a native OS file drag (Windows). paths: absolute file paths separated by \\n. "
        "Call while the left mouse button is held; returns true if dropped.");

    rec->Register("API_JKK_FileDrag_Version", (void*)FileDragVersion);
    rec->Register("APIvararg_JKK_FileDrag_Version", (void*)vararg_Version);
    rec->Register("APIdef_JKK_FileDrag_Version", (void*)
        "const char*\0\0\0Version of the JKK FileDrag extension.");
    return 1;
}
