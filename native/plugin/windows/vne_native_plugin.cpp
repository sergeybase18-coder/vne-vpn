#include "vne_native_plugin.h"
#include <windows.h>
#include <winsvc.h>
#include <wincrypt.h>
#include <shlobj.h>
#include <filesystem>
#include <fstream>
#include <thread>
#include <stdexcept>
#include <optional>
namespace vne {
constexpr UINT kComplete=WM_APP+0x39;
// Opt-in CI startup tracing contains method names only, never profile payloads.
void Trace(const char* text) {
 char path[MAX_PATH];
 const DWORD size=GetEnvironmentVariableA("VNE_STARTUP_TRACE",path,MAX_PATH);
 if(size>0 && size<MAX_PATH){std::ofstream file(path,std::ios::app);file<<text<<std::endl;}
}
using Value=flutter::EncodableValue;
std::string Quote(const std::string& value) {
 std::string out="\"";
 for(unsigned char c:value) {
  if(c=='\"'||c=='\\'){out+='\\';out+=static_cast<char>(c);}
  else if(c=='\n')out+="\\n";
  else if(c=='\r')out+="\\r";
  else if(c=='\t')out+="\\t";
  else if(c<32)throw std::runtime_error("invalid control character");
  else out+=static_cast<char>(c);
 }
 return out+'\"';
}
std::filesystem::path StoragePath() {
 PWSTR path=nullptr;
 if(FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData,0,nullptr,&path)))throw std::runtime_error("storage unavailable");
 std::filesystem::path dir(path);CoTaskMemFree(path);dir/=L"VNE";
 std::filesystem::create_directories(dir);return dir/L"profiles.dat";
}
Value Storage(const std::string& method,const std::string& payload) {
 const auto path=StoragePath();
 if(method=="save") {
  DATA_BLOB input{static_cast<DWORD>(payload.size()),reinterpret_cast<BYTE*>(const_cast<char*>(payload.data()))},output{};
  if(!CryptProtectData(&input,L"VNE profiles",nullptr,nullptr,nullptr,CRYPTPROTECT_UI_FORBIDDEN,&output))throw std::runtime_error("encryption failed");
  const auto temp=path.wstring()+L".tmp";
  std::ofstream file(temp,std::ios::binary|std::ios::trunc);
  file.write(reinterpret_cast<char*>(output.pbData),output.cbData);LocalFree(output.pbData);file.close();
  if(!file || !MoveFileExW(temp.c_str(),path.c_str(),MOVEFILE_REPLACE_EXISTING|MOVEFILE_WRITE_THROUGH))throw std::runtime_error("save failed");
  return Value(true);
 }
 if(!std::filesystem::exists(path))return Value();
 if(std::filesystem::file_size(path)>2097152)throw std::runtime_error("storage too large");
 std::ifstream file(path,std::ios::binary);std::string encrypted((std::istreambuf_iterator<char>(file)),{});
 DATA_BLOB input{static_cast<DWORD>(encrypted.size()),reinterpret_cast<BYTE*>(encrypted.data())},output{};
 if(!CryptUnprotectData(&input,nullptr,nullptr,nullptr,nullptr,CRYPTPROTECT_UI_FORBIDDEN,&output))throw std::runtime_error("decryption failed");
 std::string text(reinterpret_cast<char*>(output.pbData),output.cbData);LocalFree(output.pbData);return Value(text);
}
void EnsureServiceStarted() {
 SC_HANDLE manager=OpenSCManagerW(nullptr,nullptr,SC_MANAGER_CONNECT);
 if(!manager)throw std::runtime_error("service manager unavailable");
 SC_HANDLE service=OpenServiceW(manager,L"VNEVpn",SERVICE_START|SERVICE_QUERY_STATUS);
 CloseServiceHandle(manager);
 if(!service)throw std::runtime_error("service is not installed");
 SERVICE_STATUS_PROCESS status{};DWORD needed=0;
 if(!QueryServiceStatusEx(service,SC_STATUS_PROCESS_INFO,reinterpret_cast<LPBYTE>(&status),sizeof(status),&needed)) {
  CloseServiceHandle(service);throw std::runtime_error("service status unavailable");
 }
 if(status.dwCurrentState==SERVICE_STOPPED && !StartServiceW(service,0,nullptr)) {
  const DWORD error=GetLastError();CloseServiceHandle(service);
  if(error!=ERROR_SERVICE_ALREADY_RUNNING)throw std::runtime_error("service could not start");
  return;
 }
 CloseServiceHandle(service);
}
bool IsInstalledServicePipe(HANDLE pipe) {
 ULONG server_pid=0;
 if(!GetNamedPipeServerProcessId(pipe,&server_pid))return false;
 SC_HANDLE manager=OpenSCManagerW(nullptr,nullptr,SC_MANAGER_CONNECT);
 if(!manager)return false;
 SC_HANDLE service=OpenServiceW(manager,L"VNEVpn",SERVICE_QUERY_STATUS);
 CloseServiceHandle(manager);
 if(!service)return false;
 SERVICE_STATUS_PROCESS status{};DWORD needed=0;
 const bool queried=QueryServiceStatusEx(service,SC_STATUS_PROCESS_INFO,reinterpret_cast<LPBYTE>(&status),sizeof(status),&needed)!=FALSE;
 CloseServiceHandle(service);
 return queried && status.dwProcessId!=0 && status.dwProcessId==server_pid &&
   (status.dwCurrentState==SERVICE_RUNNING || status.dwCurrentState==SERVICE_START_PENDING);
}
std::string Rpc(const std::string& method,const std::string& payload) {
 constexpr wchar_t pipe[]=L"\\\\.\\pipe\\VNE-VPN-v1";
 EnsureServiceStarted();
 const ULONGLONG deadline=GetTickCount64()+5000;
 while(!WaitNamedPipeW(pipe,250)) {
  const DWORD error=GetLastError();
  if((error!=ERROR_FILE_NOT_FOUND && error!=ERROR_PIPE_BUSY && error!=ERROR_SEM_TIMEOUT) || GetTickCount64()>=deadline)
    throw std::runtime_error("service unavailable");
  Sleep(50);
 }
 HANDLE h=CreateFileW(pipe,GENERIC_READ|GENERIC_WRITE,0,nullptr,OPEN_EXISTING,0,nullptr);
 if(h==INVALID_HANDLE_VALUE)throw std::runtime_error("service unavailable");
 // A pipe name can be pre-created by another local user. Authenticate its
 // server process against SCM before sending any profile credentials.
 if(!IsInstalledServicePipe(h)){CloseHandle(h);throw std::runtime_error("service identity mismatch");}
 std::string request="{\"method\":"+Quote(method)+",\"payload\":"+Quote(payload)+"}\n";
 DWORD sent=0;
 if(!WriteFile(h,request.data(),static_cast<DWORD>(request.size()),&sent,nullptr)||sent!=request.size()){CloseHandle(h);throw std::runtime_error("write failed");}
 std::string response;char buf[4096];DWORD read=0;
 while(ReadFile(h,buf,sizeof(buf),&read,nullptr)&&read>0) {
  response.append(buf,read);if(response.size()>1048576){CloseHandle(h);throw std::runtime_error("response too large");}
  if(response.back()=='\n')break;
 }
 CloseHandle(h);if(response.empty())throw std::runtime_error("service did not respond");return response;
}
void Plugin::RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar){registrar->AddPlugin(std::make_unique<Plugin>(registrar));}
Plugin::Plugin(flutter::PluginRegistrarWindows* registrar):registrar_(registrar),state_(std::make_shared<State>()){
 Trace("plugin attached");
 state_->window=registrar->GetView()->GetNativeWindow();
 delegate_=registrar->RegisterTopLevelWindowProcDelegate([this](HWND,UINT message,WPARAM,LPARAM)->std::optional<LRESULT>{
  if(message!=kComplete)return std::nullopt;
  Trace("completion dispatched");
  std::vector<std::function<void()>> ready;
  {std::lock_guard<std::mutex> lock(state_->mutex);ready.swap(state_->pending);}
  for(auto& fn:ready)fn();return 0;
 });
 channel_=std::make_unique<flutter::MethodChannel<Value>>(registrar->messenger(),"vne/engine",&flutter::StandardMethodCodec::GetInstance());
 channel_->SetMethodCallHandler([this](const auto& call,auto result){Handle(call,std::move(result));});
}
Plugin::~Plugin(){
 channel_->SetMethodCallHandler(nullptr);registrar_->UnregisterTopLevelWindowProcDelegate(delegate_);
 std::lock_guard<std::mutex> lock(state_->mutex);state_->alive=false;state_->pending.clear();
}
void Plugin::Handle(const flutter::MethodCall<Value>& call,std::unique_ptr<flutter::MethodResult<Value>> result) {
 const std::string method=call.method_name();
 Trace(method.c_str());
 std::string payload="{}";if(call.arguments())if(const auto p=std::get_if<std::string>(call.arguments()))payload=*p;
 if(method=="apps"){result->Success(Value("[]"));return;}
 if(method=="vpnSettings"){result->Success();return;}
 if(method!="probe"&&method!="status"&&method!="start"&&method!="switchTo"&&method!="stop"&&method!="save"&&method!="load"){result->NotImplemented();return;}
 auto completion=std::shared_ptr<flutter::MethodResult<Value>>(std::move(result));auto state=state_;
 std::thread([state,method,payload,completion]{
  Value reply;std::string error;
  try{reply=(method=="save"||method=="load")?Storage(method,payload):Value(Rpc(method,payload));}
  catch(const std::exception&){error="Служба VNE недоступна. Установите VNE Setup и запустите приложение от администратора.";}
  std::lock_guard<std::mutex> lock(state->mutex);if(!state->alive)return;
  state->pending.push_back([reply,error,completion]{if(error.empty())completion->Success(reply);else completion->Error("VPN",error);});
  // Registration precedes SetChildContent in the generated runner. Resolve
  // the top-level parent when completing a call, after the view is attached.
  Trace("completion queued");
  if(!PostMessageW(GetAncestor(state->window,GA_ROOT),kComplete,0,0))Trace("post failed");
 }).detach();
}
}
