#ifndef RUNNER_APP_UPDATE_CHANNEL_HANDLER_H_
#define RUNNER_APP_UPDATE_CHANNEL_HANDLER_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/method_result.h>
#include <windows.h>

#include <memory>
#include <string>

// Zero-plugin MethodChannel handler (`com.pureread.app/update`) providing
// runtime metadata, HTTPS browser open, Explorer reveal, graceful exit, and
// detached/elevated PowerShell updater execution on Windows.
class AppUpdateChannelHandler {
 public:
  AppUpdateChannelHandler(flutter::BinaryMessenger* messenger, HWND hwnd);
  ~AppUpdateChannelHandler();

  void Shutdown();

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  flutter::EncodableMap BuildRuntimeInfo() const;
  bool OpenExternalUrl(const std::string& raw_url) const;
  bool RevealFileInExplorer(const std::string& raw_path) const;
  flutter::EncodableMap LaunchWindowsUpdater(
      const std::string& script_path,
      const std::string& config_path,
      bool elevate) const;

  HWND hwnd_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_APP_UPDATE_CHANNEL_HANDLER_H_
