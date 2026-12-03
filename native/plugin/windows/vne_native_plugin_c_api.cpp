#include "include/vne_native/vne_native_plugin_c_api.h"
#include <flutter/plugin_registrar_windows.h>
#include "vne_native_plugin.h"
void VneNativePluginCApiRegisterWithRegistrar(FlutterDesktopPluginRegistrarRef registrar) {
 vne::Plugin::RegisterWithRegistrar(flutter::PluginRegistrarManager::GetInstance()->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}
