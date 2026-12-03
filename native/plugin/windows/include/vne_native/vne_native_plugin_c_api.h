#ifndef VNE_NATIVE_PLUGIN_C_API_H_
#define VNE_NATIVE_PLUGIN_C_API_H_
#include <flutter_plugin_registrar.h>
#ifdef FLUTTER_PLUGIN_IMPL
#define VNE_EXPORT __declspec(dllexport)
#else
#define VNE_EXPORT __declspec(dllimport)
#endif
#ifdef __cplusplus
extern "C" {
#endif
VNE_EXPORT void VneNativePluginCApiRegisterWithRegistrar(FlutterDesktopPluginRegistrarRef registrar);
#ifdef __cplusplus
}
#endif
#endif
