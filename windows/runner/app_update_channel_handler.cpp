#include "app_update_channel_handler.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include <cwchar>
#include <vector>

#include "utils.h"

namespace {

constexpr char kUpdateChannelName[] = "com.pureread.app/update";

std::wstring Utf16FromUtf8Strict(const std::string& utf8) {
  if (utf8.empty()) {
    return std::wstring();
  }
  const int input_len = static_cast<int>(utf8.size());
  const int target_len = ::MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(), input_len, nullptr, 0);
  if (target_len <= 0) {
    return std::wstring();
  }
  std::wstring out(static_cast<size_t>(target_len), L'\0');
  const int written = ::MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(), input_len, out.data(),
      target_len);
  if (written <= 0) {
    return std::wstring();
  }
  return out;
}

bool HasCaseInsensitiveSuffix(const std::wstring& value,
                              const std::wstring& suffix) {
  if (value.size() < suffix.size()) {
    return false;
  }
  const size_t offset = value.size() - suffix.size();
  return ::_wcsicmp(value.c_str() + offset, suffix.c_str()) == 0;
}

bool IsExistingRegularFile(const std::wstring& path) {
  if (path.empty()) {
    return false;
  }
  const DWORD attrs = ::GetFileAttributesW(path.c_str());
  return attrs != INVALID_FILE_ATTRIBUTES &&
         (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

std::wstring ParentDirectory(const std::wstring& path) {
  const size_t pos = path.find_last_of(L"\\/");
  if (pos == std::wstring::npos) {
    return std::wstring();
  }
  return path.substr(0, pos);
}

std::wstring ResolveSystemPowerShellPath() {
  std::vector<wchar_t> win_dir(MAX_PATH, L'\0');
  const UINT len = ::GetSystemWindowsDirectoryW(
      win_dir.data(), static_cast<UINT>(win_dir.size()));
  if (len == 0 || len >= win_dir.size()) {
    return std::wstring();
  }
  std::wstring path(win_dir.data(), len);
  if (!path.empty() && path.back() != L'\\' && path.back() != L'/') {
    path.push_back(L'\\');
  }
  path.append(L"System32\\WindowsPowerShell\\v1.0\\powershell.exe");
  return IsExistingRegularFile(path) ? path : std::wstring();
}

std::string ReadArgumentString(const flutter::EncodableMap* args,
                               const char* key) {
  if (!args) {
    return std::string();
  }
  const auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) {
    return std::string();
  }
  if (const auto* val = std::get_if<std::string>(&it->second)) {
    return *val;
  }
  return std::string();
}

bool ReadArgumentBool(const flutter::EncodableMap* args,
                      const char* key,
                      bool default_value) {
  if (!args) {
    return default_value;
  }
  const auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) {
    return default_value;
  }
  if (const auto* val = std::get_if<bool>(&it->second)) {
    return *val;
  }
  return default_value;
}

flutter::EncodableMap MakeOutcome(const std::string& outcome,
                                  const std::string& message) {
  flutter::EncodableMap map;
  map[flutter::EncodableValue("outcome")] = flutter::EncodableValue(outcome);
  map[flutter::EncodableValue("message")] = flutter::EncodableValue(message);
  return map;
}

}  // namespace

AppUpdateChannelHandler::AppUpdateChannelHandler(
    flutter::BinaryMessenger* messenger, HWND hwnd)
    : hwnd_(hwnd) {
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, kUpdateChannelName,
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleMethodCall(call, std::move(result)); });
}

AppUpdateChannelHandler::~AppUpdateChannelHandler() { Shutdown(); }

void AppUpdateChannelHandler::Shutdown() {
  if (channel_) {
    channel_->SetMethodCallHandler(nullptr);
    channel_.reset();
  }
}

void AppUpdateChannelHandler::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());

  if (method == "getRuntimeInfo") {
    result->Success(flutter::EncodableValue(BuildRuntimeInfo()));
    return;
  }

  if (method == "openExternalUrl") {
    const std::string url = ReadArgumentString(args, "url");
    result->Success(flutter::EncodableValue(OpenExternalUrl(url)));
    return;
  }

  if (method == "revealFileInExplorer") {
    const std::string path = ReadArgumentString(args, "filePath");
    result->Success(flutter::EncodableValue(RevealFileInExplorer(path)));
    return;
  }

  if (method == "launchWindowsUpdater") {
    const std::string script_path = ReadArgumentString(args, "scriptPath");
    const std::string config_path = ReadArgumentString(args, "configPath");
    const bool elevate = ReadArgumentBool(args, "elevate", false);
    result->Success(flutter::EncodableValue(
        LaunchWindowsUpdater(script_path, config_path, elevate)));
    return;
  }

  if (method == "requestAppExit") {
    if (hwnd_) {
      ::PostMessageW(hwnd_, WM_CLOSE, 0, 0);
    }
    result->Success();
    return;
  }

  if (method == "installAndroidApk") {
    result->Success(flutter::EncodableValue(MakeOutcome(
        "unsupported", "Android APK install is not supported on Windows.")));
    return;
  }

  if (method == "openUnknownSourcesSettings") {
    result->Success(flutter::EncodableValue(false));
    return;
  }

  result->NotImplemented();
}

flutter::EncodableMap AppUpdateChannelHandler::BuildRuntimeInfo() const {
#if defined(FLUTTER_VERSION)
  std::string raw_version = FLUTTER_VERSION;
#else
  std::string raw_version = "0.6.0";
#endif
#if defined(FLUTTER_VERSION_BUILD)
  const int64_t version_code = static_cast<int64_t>(FLUTTER_VERSION_BUILD);
  if (raw_version.find('+') == std::string::npos && version_code > 0) {
    raw_version.push_back('+');
    raw_version.append(std::to_string(version_code));
  }
#else
  const int64_t version_code = 1;
#endif

  std::vector<wchar_t> exe_buf(32768, L'\0');
  const DWORD exe_len = ::GetModuleFileNameW(
      nullptr, exe_buf.data(), static_cast<DWORD>(exe_buf.size()));
  const std::string exe_path =
      exe_len > 0 ? Utf8FromUtf16(exe_buf.data()) : std::string();

  flutter::EncodableList abis;
  abis.push_back(flutter::EncodableValue("x64"));

  flutter::EncodableMap info;
  info[flutter::EncodableValue("rawVersion")] =
      flutter::EncodableValue(raw_version);
  info[flutter::EncodableValue("versionName")] =
      flutter::EncodableValue(raw_version);
  info[flutter::EncodableValue("versionCode")] =
      flutter::EncodableValue(version_code);
  info[flutter::EncodableValue("platform")] =
      flutter::EncodableValue("windows");
  info[flutter::EncodableValue("supportedAbis")] =
      flutter::EncodableValue(std::move(abis));
  info[flutter::EncodableValue("executablePath")] =
      flutter::EncodableValue(exe_path);
  info[flutter::EncodableValue("pid")] =
      flutter::EncodableValue(static_cast<int64_t>(::GetCurrentProcessId()));
  info[flutter::EncodableValue("canRequestPackageInstalls")] =
      flutter::EncodableValue(true);
  return info;
}

bool AppUpdateChannelHandler::OpenExternalUrl(
    const std::string& raw_url) const {
  const std::wstring wide_url = Utf16FromUtf8Strict(raw_url);
  if (wide_url.size() <= 8 ||
      ::_wcsnicmp(wide_url.c_str(), L"https://", 8) != 0) {
    return false;
  }
  const HINSTANCE handle = ::ShellExecuteW(
      hwnd_, L"open", wide_url.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(handle) > 32;
}

bool AppUpdateChannelHandler::RevealFileInExplorer(
    const std::string& raw_path) const {
  const std::wstring wide_path = Utf16FromUtf8Strict(raw_path);
  if (wide_path.empty() ||
      ::GetFileAttributesW(wide_path.c_str()) == INVALID_FILE_ATTRIBUTES) {
    return false;
  }
  const std::wstring params = L"/select,\"" + wide_path + L"\"";
  const HINSTANCE handle = ::ShellExecuteW(
      hwnd_, L"open", L"explorer.exe", params.c_str(), nullptr, SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(handle) > 32;
}

flutter::EncodableMap AppUpdateChannelHandler::LaunchWindowsUpdater(
    const std::string& script_path,
    const std::string& config_path,
    bool elevate) const {
  const std::wstring wide_script = Utf16FromUtf8Strict(script_path);
  const std::wstring wide_config = Utf16FromUtf8Strict(config_path);
  if (!HasCaseInsensitiveSuffix(wide_script, L".ps1") ||
      !HasCaseInsensitiveSuffix(wide_config, L".json") ||
      !IsExistingRegularFile(wide_script) ||
      !IsExistingRegularFile(wide_config)) {
    return MakeOutcome("failed", "Updater script or config file does not exist.");
  }

  const std::wstring script_dir = ParentDirectory(wide_script);
  const std::wstring config_dir = ParentDirectory(wide_config);
  if (script_dir.empty() ||
      ::_wcsicmp(script_dir.c_str(), config_dir.c_str()) != 0) {
    return MakeOutcome("failed", "Updater script and config must share the same directory.");
  }

  const std::wstring ps_path = ResolveSystemPowerShellPath();
  if (ps_path.empty()) {
    return MakeOutcome("failed", "System PowerShell executable was not found.");
  }

  const std::wstring args =
      L"-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden "
      L"-File \"" +
      wide_script + L"\" -ConfigPath \"" + wide_config + L"\"";

  if (elevate) {
    SHELLEXECUTEINFOW sei{};
    sei.cbSize = sizeof(sei);
    sei.fMask = SEE_MASK_NOCLOSEPROCESS;
    sei.hwnd = hwnd_;
    sei.lpVerb = L"runas";
    sei.lpFile = ps_path.c_str();
    sei.lpParameters = args.c_str();
    sei.lpDirectory = script_dir.c_str();
    sei.nShow = SW_HIDE;

    if (!::ShellExecuteExW(&sei)) {
      const DWORD err = ::GetLastError();
      if (err == ERROR_CANCELLED) {
        return MakeOutcome("elevationDeclined", "UAC elevation cancelled by user.");
      }
      return MakeOutcome("failed", "Failed to launch elevated PowerShell updater.");
    }
    if (sei.hProcess) {
      ::CloseHandle(sei.hProcess);
    }
    return MakeOutcome("launched", "Launched elevated updater process.");
  }

  std::wstring cmd_line = L"\"" + ps_path + L"\" " + args;
  STARTUPINFOW si{};
  si.cb = sizeof(si);
  PROCESS_INFORMATION pi{};

  BOOL started = ::CreateProcessW(
      ps_path.c_str(), cmd_line.data(), nullptr, nullptr, FALSE,
      DETACHED_PROCESS | CREATE_NO_WINDOW | CREATE_BREAKAWAY_FROM_JOB, nullptr,
      script_dir.c_str(), &si, &pi);
  if (!started) {
    // Retry without CREATE_BREAKAWAY_FROM_JOB if restricted by job object.
    started = ::CreateProcessW(
        ps_path.c_str(), cmd_line.data(), nullptr, nullptr, FALSE,
        DETACHED_PROCESS | CREATE_NO_WINDOW, nullptr, script_dir.c_str(), &si,
        &pi);
  }
  if (!started) {
    return MakeOutcome("failed", "Failed to launch detached updater process.");
  }

  if (pi.hThread) {
    ::CloseHandle(pi.hThread);
  }
  if (pi.hProcess) {
    ::CloseHandle(pi.hProcess);
  }
  return MakeOutcome("launched", "Launched updater process.");
}
