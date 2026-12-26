#include "flutter_window.h"
#include "windows_notifier.h"

#include <optional>
#include <string>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  astracast_win::EnsureAppUserModelIdRegistered();

  auto capture_channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(),
      "com.astracast/capture",
      &flutter::StandardMethodCodec::GetInstance());
  capture_channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        const auto& method = call.method_name();
        if (method == "checkNotificationPermission") {
          result->Success(flutter::EncodableValue("granted"));
        } else if (method == "requestNotificationPermission") {
          astracast_win::EnsureAppUserModelIdRegistered();
          result->Success(flutter::EncodableValue(true));
        } else if (method == "openNotificationSettings") {
          bool ok = astracast_win::OpenWindowsNotificationSettings();
          result->Success(flutter::EncodableValue(ok));
        } else if (method == "showDuelNotice") {
          std::string id;
          std::string title = "AstroDX 赛场提示";
          std::string body;
          if (const auto* map = std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto getStr = [map](const char* key) -> std::string {
              auto it = map->find(flutter::EncodableValue(key));
              if (it != map->end()) {
                if (const auto* s = std::get_if<std::string>(&it->second)) return *s;
              }
              return "";
            };
            id = getStr("id");
            std::string t = getStr("title");
            if (!t.empty()) title = t;
            body = getStr("body");
          }
          bool ok = astracast_win::ShowWindowsToastNotice(id, title, body);
          result->Success(flutter::EncodableValue(ok));
        } else if (method == "prepareScreenCapture" || method == "stopScreenCapture") {
          result->Success(flutter::EncodableValue(true));
        } else {
          result->NotImplemented();
        }
      });
  // Keep channel alive for the engine lifetime by releasing ownership intentionally.
  capture_channel.release();

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
