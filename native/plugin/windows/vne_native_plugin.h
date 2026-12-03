#pragma once
#include <flutter/plugin_registrar_windows.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <memory>
#include <mutex>
#include <functional>
#include <vector>
namespace vne {
struct State {
 std::mutex mutex;
 bool alive=true;
 HWND window=nullptr;
 std::vector<std::function<void()>> pending;
};
class Plugin : public flutter::Plugin {
 public:
 static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);
 explicit Plugin(flutter::PluginRegistrarWindows* registrar);
 ~Plugin() override;
 private:
 void Handle(const flutter::MethodCall<flutter::EncodableValue>& call, std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
 flutter::PluginRegistrarWindows* registrar_;
 int delegate_=-1;
 std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
 std::shared_ptr<State> state_;
};
}
