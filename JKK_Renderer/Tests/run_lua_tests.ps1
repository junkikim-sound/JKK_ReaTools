param([string]$LuaDll='C:/Program Files/lua/lua55.dll')
# Local development helper. The product runs inside REAPER's Lua runtime.
$ErrorActionPreference='Stop'
if (-not (Test-Path -LiteralPath $LuaDll)) { throw 'Pass -LuaDll pointing to a Lua 5.5 shared library, or run test_video.lua with Lua 5.3+.' }
$dllPath=[IO.Path]::GetFullPath($LuaDll).Replace('\','/')
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class JkkLuaTests {
 [DllImport("$dllPath", CallingConvention=CallingConvention.Cdecl)] public static extern IntPtr luaL_newstate();
 [DllImport("$dllPath", CallingConvention=CallingConvention.Cdecl)] public static extern void luaL_openselectedlibs(IntPtr l,uint load,uint preload);
 [DllImport("$dllPath", CallingConvention=CallingConvention.Cdecl)] public static extern int luaL_loadfilex(IntPtr l, [MarshalAs(UnmanagedType.LPUTF8Str)] string f, IntPtr mode);
 [DllImport("$dllPath", CallingConvention=CallingConvention.Cdecl)] public static extern IntPtr lua_tolstring(IntPtr l,int i,IntPtr len);
 [DllImport("$dllPath", CallingConvention=CallingConvention.Cdecl)] public static extern int lua_pcallk(IntPtr l,int n,int r,int e,IntPtr ctx,IntPtr k);
 [DllImport("$dllPath", CallingConvention=CallingConvention.Cdecl)] public static extern void lua_close(IntPtr l);
}
"@
foreach ($file in (Get-ChildItem (Join-Path $PSScriptRoot '..') -Recurse -File -Filter '*.lua')) {
    $l=[JkkLuaTests]::luaL_newstate()
    try {
        $rc=[JkkLuaTests]::luaL_loadfilex($l,$file.FullName,[IntPtr]::Zero)
        if ($rc -ne 0) { throw [Runtime.InteropServices.Marshal]::PtrToStringUTF8([JkkLuaTests]::lua_tolstring($l,-1,[IntPtr]::Zero)) }
        'PASS syntax: '+$file.Name
    } finally { [JkkLuaTests]::lua_close($l) }
}
$l=[JkkLuaTests]::luaL_newstate()
try {
    [JkkLuaTests]::luaL_openselectedlibs($l,[uint32]::MaxValue,0)
    $rc=[JkkLuaTests]::luaL_loadfilex($l,(Join-Path $PSScriptRoot 'test_video.lua'),[IntPtr]::Zero)
    if ($rc -eq 0) { $rc=[JkkLuaTests]::lua_pcallk($l,0,0,0,[IntPtr]::Zero,[IntPtr]::Zero) }
    if ($rc -ne 0) { throw [Runtime.InteropServices.Marshal]::PtrToStringUTF8([JkkLuaTests]::lua_tolstring($l,-1,[IntPtr]::Zero)) }
} finally { [JkkLuaTests]::lua_close($l) }
