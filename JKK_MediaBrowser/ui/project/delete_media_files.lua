-- @noindex
local Paths=require('storage.paths')
local M={}

local function powershell_command(file)
  local script=[[
$ProgressPreference='SilentlyContinue'
$ErrorActionPreference='Stop'
$reparse=[IO.FileAttributes]::ReparsePoint
foreach ($path in [IO.File]::ReadAllLines(']]..file:gsub("'","''")..[[')) {
  try {
    $file=Get-Item -LiteralPath $path -Force
    if ($file -isnot [IO.FileInfo]) { continue }
    $item=$file
    while ($item -and -not ($item.Attributes -band $reparse)) {
      if ($item -is [IO.FileInfo]) { $item=$item.Directory } else { $item=$item.Parent }
    }
    if ($item) { continue }
    [IO.File]::Delete($file.FullName)
    'JKK_MEDIA_DELETED'
  } catch { }
}
]]
  local bytes={}
  for _,code in utf8.codes(script) do
    if code<0x10000 then bytes[#bytes+1]=string.pack('<I2',code)
    else
      local pair=code-0x10000
      bytes[#bytes+1]=string.pack('<I2I2',0xd800+(pair>>10),0xdc00+(pair&1023))
    end
  end
  local alphabet='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  local data=table.concat(bytes)
  local encoded={}
  for i=1,#data,3 do
    local a,b,c=data:byte(i,i+2)
    local n=(a<<16)|((b or 0)<<8)|(c or 0)
    local function digit(shift)
      local index=((n>>shift)&63)+1
      return alphabet:sub(index,index)
    end
    encoded[#encoded+1]=digit(18)..digit(12)..(b and digit(6) or '=')..(c and digit(0) or '=')
  end
  local system_root=os.getenv('SystemRoot') or 'C:\\Windows'
  return '"'..system_root..'\\System32\\WindowsPowerShell\\v1.0\\powershell.exe" -NoProfile -NonInteractive -EncodedCommand '..table.concat(encoded)
end

local function shell_word(text)
  return "'"..text:gsub("'","'\\''").."'"
end

local function unix_command(file)
  return '/bin/sh -c '..shell_word([[
while IFS= read -r path; do
  [ -f "$path" ] || continue
  item=$path
  while [ -n "$item" ] && [ ! -L "$item" ]; do item=${item%/*}; done
  [ -z "$item" ] && /bin/rm -- "$path" && printf 'JKK_MEDIA_DELETED\n'
done < "$1"
]])..' sh '..shell_word(file)
end

function M.delete(r,paths)
  if not r.ExecProcess or not r.genGuid then return 0 end
  local name='delete-'..r.genGuid():gsub('[^%w]','')..'.txt'
  local file=Paths.file('project_bay',name,true)
  if not file then return 0 end
  local list=io.open(file,'wb')
  if not list then return 0 end
  for _,path in ipairs(paths) do
    if not path:find('[\r\n%z]') then list:write(path,'\n') end
  end
  list:close()
  local build=package.config:sub(1,1)=='\\' and powershell_command or unix_command
  local ok,command=pcall(build,file)
  local ran,output
  if ok then ran,output=pcall(r.ExecProcess,command,10000) end
  os.remove(file)
  local _,count=tostring(ran and output or ''):gsub('JKK_MEDIA_DELETED','')
  return count
end

return M
