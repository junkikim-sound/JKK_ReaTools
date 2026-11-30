// JKK Unreal SoundWave extractor. No Unreal Editor, project loading or source writes.
// Build against the local Unreal Engine OodleDataCompression / UEWavComp SDKs.
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include "oodle2.h"
#include "uewav.h"

using Bytes=std::vector<uint8_t>;
namespace fs=std::filesystem;
static fs::path long_path(const fs::path& path) {
  auto s=fs::absolute(path).lexically_normal().make_preferred().wstring();
  if(s.rfind(L"\\\\?\\",0)==0)return fs::path(s);
  if(s.rfind(L"\\\\",0)==0)return fs::path(L"\\\\?\\UNC\\"+s.substr(2));
  return fs::path(L"\\\\?\\"+s);
}
static constexpr uint64_t MaxBytes=512ull*1024*1024;
static uint32_t be32(const uint8_t* p) { return uint32_t(p[0])<<24|uint32_t(p[1])<<16|uint32_t(p[2])<<8|p[3]; }
static uint64_t be64(const uint8_t* p) { return uint64_t(be32(p))<<32|be32(p+4); }
static uint16_t le16(const uint8_t* p) { return uint16_t(p[0])|uint16_t(p[1])<<8; }
static uint32_t le32(const uint8_t* p) { return uint32_t(le16(p))|uint32_t(le16(p+2))<<16; }
static uint32_t crc32(const uint8_t* p,size_t n) {
  uint32_t crc=~0u;
  while(n--) { crc^=*p++;for(int j=0;j<8;j++) crc=(crc>>1)^(0xedb88320u & (0u-(crc&1))); }
  return ~crc;
}
static Bytes read(const fs::path& path) {
  std::ifstream f(path,std::ios::binary|std::ios::ate);
  if(!f) throw std::runtime_error("Cannot read staged asset");
  auto n=f.tellg();if(n<0||uint64_t(n)>MaxBytes) throw std::runtime_error("Asset exceeds the 512 MiB extraction limit");
  Bytes b(static_cast<size_t>(n));f.seekg(0);
  if(!f.read(reinterpret_cast<char*>(b.data()),b.size())) throw std::runtime_error("Incomplete asset read");
  return b;
}
static bool lz4(const uint8_t* s,size_t n,uint8_t* d,size_t out) {
  size_t p=0,q=0;
  auto length=[&](size_t base,size_t& value) {
    value=base;
    if(base==15) { uint8_t x;do { if(p>=n)return false;x=s[p++];value+=x; }while(x==255); }
    return true;
  };
  while(p<n) {
    uint8_t token=s[p++];size_t literals;
    if(!length(token>>4,literals)||literals>n-p||literals>out-q)return false;
    memcpy(d+q,s+p,literals);p+=literals;q+=literals;
    if(p==n)return q==out;
    if(p+2>n)return false;
    size_t distance=le16(s+p);p+=2;
    if(!distance||distance>q)return false;
    size_t match;if(!length(token&15,match))return false;match+=4;
    if(match>out-q)return false;
    for(size_t k=0;k<match;k++)d[q+k]=d[q+k-distance];
    q+=match;
  }
  return q==out;
}
static Bytes unpack(const Bytes& file,size_t start) {
  if(file.size()-start<64)throw std::runtime_error("Truncated compressed-buffer header");
  const auto* h=file.data()+start;
  uint8_t method=h[8],power=h[11];uint32_t count=be32(h+12);
  uint64_t raw=be64(h+16),packed=be64(h+24);
  if(!raw||raw>MaxBytes||packed<64||packed>file.size()-start)throw std::runtime_error("Invalid compressed-buffer size");
  if(method!=0&&method!=3&&method!=4)throw std::runtime_error("Unsupported Unreal bulk compression method");
  uint64_t meta=method?uint64_t(count)*4:0;
  if(meta>packed-64||crc32(h+8,size_t(56+meta))!=be32(h+4))throw std::runtime_error("Compressed-buffer header CRC mismatch");
  Bytes result(static_cast<size_t>(raw));
  if(method==0) {
    if(packed!=raw+64)throw std::runtime_error("Invalid uncompressed buffer size");
    memcpy(result.data(),h+64,size_t(raw));return result;
  }
  if(power<12||power>28)throw std::runtime_error("Invalid compression block size");
  uint64_t block=1ull<<power;
  if(count!=(raw+block-1)/block)throw std::runtime_error("Invalid compression block count");
  uint64_t p=64+meta,q=0;
  for(uint32_t i=0;i<count;i++) {
    uint32_t n=be32(h+64+uint64_t(i)*4);
    size_t expected=size_t(std::min(block,raw-q));
    if(!n||n>packed-p)throw std::runtime_error("Truncated compressed audio block");
    if(n==expected)memcpy(result.data()+q,h+p,n);
    else if(method==3) {
      auto got=OodleLZ_Decompress(h+p,n,result.data()+q,expected,
        OodleLZ_FuzzSafe_Yes,OodleLZ_CheckCRC_Yes,OodleLZ_Verbosity_None);
      if(got!=expected)throw std::runtime_error("Oodle audio block decompression failed");
    } else if(!lz4(h+p,n,result.data()+q,expected))throw std::runtime_error("LZ4 audio block decompression failed");
    p+=n;q+=expected;
  }
  if(p!=packed||q!=raw)throw std::runtime_error("Audio block size mismatch");
  return result;
}
// Preserve all WAV chunks. Only the UEWav sample transform and format tag
// change, matching SoundExporterWAV for the supported editor SoundWaves.
static Bytes wave(const Bytes& bytes,size_t start) {
  if(start+12>bytes.size()||memcmp(bytes.data()+start,"RIFF",4)||memcmp(bytes.data()+start+8,"WAVE",4))
    throw std::runtime_error("No RIFF/WAVE payload");
  uint64_t length=uint64_t(le32(bytes.data()+start+4))+8;
  if(length<44||length>bytes.size()-start)throw std::runtime_error("Incomplete WAV payload");
  size_t fmt=0,data=0;uint32_t data_size=0;
  for(uint64_t p=12;p+8<=length;) {
    const uint8_t* chunk=bytes.data()+start+p;
    uint32_t n=le32(chunk+4);
    if(n>length-p-8)throw std::runtime_error("Invalid WAV chunk size");
    if(!memcmp(chunk,"fmt ",4)&&n>=16)fmt=size_t(p+8);
    if(!memcmp(chunk,"data",4)) { data=size_t(p+8);data_size=n; }
    p+=8ull+n+(n&1);
  }
  if(!fmt||!data||!data_size)throw std::runtime_error("WAV is missing audio chunks");
  const uint8_t* format=bytes.data()+start+fmt;
  uint16_t tag=le16(format),channels=le16(format+2),bits=le16(format+14);
  uint32_t rate=le32(format+4);
  if(!channels||channels>32||rate<1000||rate>768000||!bits||bits>64||bits%8||data_size%(channels*(bits/8)))
    throw std::runtime_error("Invalid WAV audio format");
  if(tag!=1&&tag!=3&&tag!=0xffff)throw std::runtime_error("Unsupported WAV audio encoding");
  Bytes result(bytes.begin()+start,bytes.begin()+start+size_t(length));
  if(tag==0xffff) {
    if(bits!=16)throw std::runtime_error("UEWav requires 16-bit samples");
    size_t samples=data_size/2;
    std::vector<short> audio(samples),scratch(samples);
    memcpy(audio.data(),result.data()+data,data_size);
    uewav_decode16(audio.data(),scratch.data(),samples,channels);
    memcpy(result.data()+data,audio.data(),data_size);
    result[fmt]=1;result[fmt+1]=0;
  }
  return result;
}
static Bytes extract(const fs::path& asset) {
  std::vector<fs::path> inputs{asset};
  for(auto extension:{L".uexp",L".ubulk",L".uptnl"}) {
    auto p=asset;p.replace_extension(extension);if(fs::exists(p))inputs.push_back(p);
  }
  std::string error="No supported editor SoundWave audio payload (cooked/virtualized assets require another backend)";
  for(const auto& input:inputs) {
    Bytes b=read(input);
    for(size_t p=0;p+64<=b.size();p++) {
      if(be32(b.data()+p)!=0xb7756362)continue;
      try {
        auto payload=unpack(b,p);
        auto audio=wave(payload,0);
        if(audio.size()!=payload.size())throw std::runtime_error("Concatenated multichannel WAV payload is not supported yet");
        return audio;
      }catch(const std::exception& e) { error=e.what(); }
    }
    for(size_t p=0;p+44<=b.size();p++) {
      if(memcmp(b.data()+p,"RIFF",4))continue;
      try { return wave(b,p); }catch(const std::exception&) {}
    }
  }
  throw std::runtime_error(error);
}
static uint64_t erase_cache_tree(const fs::path& path) {
  DWORD attrs=GetFileAttributesW(path.c_str());
  if(attrs==INVALID_FILE_ATTRIBUTES) {
    if(GetLastError()==ERROR_FILE_NOT_FOUND||GetLastError()==ERROR_PATH_NOT_FOUND)return 0;
    throw std::runtime_error("Cannot inspect Unreal temporary cache");
  }
  // Never traverse directory junctions/symlinks: remove the link itself only.
  uint64_t count=0;
  if((attrs&FILE_ATTRIBUTE_DIRECTORY)&&!(attrs&FILE_ATTRIBUTE_REPARSE_POINT)) {
    std::vector<fs::path> children;
    for(auto& child:fs::directory_iterator(path))children.push_back(child.path());
    for(auto& child:children)count+=erase_cache_tree(child);
  }
  if(attrs&FILE_ATTRIBUTE_READONLY)SetFileAttributesW(path.c_str(),attrs&~FILE_ATTRIBUTE_READONLY);
  BOOL removed=(attrs&FILE_ATTRIBUTE_DIRECTORY)?RemoveDirectoryW(path.c_str()):DeleteFileW(path.c_str());
  if(!removed)throw std::runtime_error("Unreal temporary cache is locked or cannot be deleted");
  return count+1;
}
static uint64_t clear_cache() {
  std::vector<wchar_t> buffer(32768);
  DWORD n=GetModuleFileNameW(nullptr,buffer.data(),DWORD(buffer.size()));
  if(!n||n>=buffer.size())throw std::runtime_error("Cannot locate the Unreal converter");
  fs::path app=fs::path(std::wstring(buffer.data(),n)).parent_path().parent_path();
  auto user=app/L"user_data",runtime=user/L"runtime_cache",target=runtime/L"unreal";
  // This command accepts NO caller-supplied deletion path. Its absolute target
  // is fixed under the executable's own JKK Media Browser directory.
  for(auto p:{user,runtime}) {
    DWORD attrs=GetFileAttributesW(long_path(p).c_str());
    if(attrs!=INVALID_FILE_ATTRIBUTES&&(attrs&FILE_ATTRIBUTE_REPARSE_POINT))
      throw std::runtime_error("Refusing to follow a cache-parent directory link");
  }
  return erase_cache_tree(long_path(target));
}
int wmain(int argc,wchar_t** argv) {
  try {
    if(argc==2&&std::wstring(argv[1])==L"--clear-cache") {
      auto count=clear_cache();std::cout<<"JKK_UNREAL_CACHE_CLEARED "<<count<<"\n";return 0;
    }
    if(argc!=3)throw std::runtime_error("Usage: jkk_unreal_extract.exe staged.uasset output.wav");
    fs::path input=long_path(argv[1]),output=long_path(argv[2]);
    if(fs::weakly_canonical(input)==fs::weakly_canonical(output))throw std::runtime_error("Input and output must differ");
    auto audio=extract(input);
    std::ofstream f(output,std::ios::binary|std::ios::trunc);
    if(!f||!f.write(reinterpret_cast<const char*>(audio.data()),audio.size()))throw std::runtime_error("Cannot write private WAV output");
    f.close();if(!f)throw std::runtime_error("Could not finish WAV output");
    std::cout<<"JKK_UNREAL_WAV_OK "<<audio.size()<<"\n";return 0;
  }catch(const std::exception& e) { std::cout<<"JKK_UNREAL_WAV_ERROR "<<e.what()<<"\n";return 1; }
}
