/* cxnbtest: libndk_translation の NativeBridgeItf.isPathSupported / isSupported が、どのパスを「翻訳する」と答えるかを見る
 * (ColorOS x86 の調査用。ISO には入れない) */
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>

struct NativeBridgeCallbacks {
  uint32_t version;
  void* initialize;
  void* loadLibrary;
  void* getTrampoline;
  _Bool (*isSupported)(const char*);
  void* getAppEnv;
  void* isCompatibleWith;
  void* getSignalHandler;
  void* unloadLibrary;
  void* getError;
  _Bool (*isPathSupported)(const char*);
};

int main(int argc, char** argv) {
  void* h = dlopen("libndk_translation.so", RTLD_NOW);
  if (!h) {
    printf("dlopen: %s\n", dlerror());
    return 1;
  }
  const struct NativeBridgeCallbacks* nb = (const struct NativeBridgeCallbacks*)dlsym(h, "NativeBridgeItf");
  if (!nb) {
    printf("no NativeBridgeItf\n");
    return 1;
  }
  printf("version %u\n", nb->version);
  static const char* def[] = {
      "/data/app/~~x/com.google.android.webview-y/lib/x86_64",
      "/data/app/~~x/com.google.android.apps.maps-y/lib/arm64",
      "/data/app/~~x/com.google.android.apps.maps-y/base.apk!/lib/arm64-v8a",
      "/system/app/Weather/lib/arm64",
      "/product/app/WebViewGoogle/WebViewGoogle.apk!/lib/x86_64",
      "/data/user_de/0/com.google.android.gms/app_chimera/m/00000001/dl-x/lib/x86_64",
      "/data/user_de/0/com.google.android.gms/app_chimera/m/00000001/dl-x/lib/arm64",
      "/system/lib64",
      "",
  };
  const char** paths = argc > 1 ? (const char**)(argv + 1) : def;
  int n = argc > 1 ? argc - 1 : (int)(sizeof(def) / sizeof(def[0]));
  for (int i = 0; i < n; i++)
    printf("isPathSupported=%d isSupported=%d  %s\n", nb->version >= 3 && nb->isPathSupported ? nb->isPathSupported(paths[i]) : -1,
           nb->isSupported ? nb->isSupported(paths[i]) : -1, paths[i]);
  return 0;
}
