#include "app_update_channel_handler.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <shlobj.h>
#include <winver.h>

#include <cwchar>
#include <cwctype>
#include <vector>

#include "utils.h"

namespace {

constexpr char kUpdateChannelName[] = "com.pureread.app/update";
constexpr wchar_t kApplyScriptFileName[] = L"apply_update.ps1";
constexpr wchar_t kUpdatePlanFileName[] = L"update_plan.json";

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

std::wstring BaseName(const std::wstring& path) {
  const size_t pos = path.find_last_of(L'\\');
  return pos == std::wstring::npos ? path : path.substr(pos + 1);
}

bool EqualsIgnoreCase(const std::wstring& a, const std::wstring& b) {
  return ::_wcsicmp(a.c_str(), b.c_str()) == 0;
}

bool HasForbiddenPathChars(const std::wstring& path) {
  for (const wchar_t ch : path) {
    if (ch == L'/' || ch < 0x20) {
      return true;
    }
  }
  return false;
}

std::wstring StripTrailingBackslashes(std::wstring path) {
  while (path.size() > 3 && path.back() == L'\\') {
    path.pop_back();
  }
  return path;
}

std::wstring NormalizeFullPath(const std::wstring& path) {
  std::vector<wchar_t> buffer(32768, L'\0');
  const DWORD len = ::GetFullPathNameW(
      path.c_str(), static_cast<DWORD>(buffer.size()), buffer.data(), nullptr);
  if (len == 0 || len >= buffer.size()) {
    return std::wstring();
  }
  std::wstring full_path(buffer.data(), len);
  std::vector<wchar_t> long_buffer(32768, L'\0');
  const DWORD long_len = ::GetLongPathNameW(
      full_path.c_str(), long_buffer.data(),
      static_cast<DWORD>(long_buffer.size()));
  if (long_len > 0 && long_len < long_buffer.size()) {
    full_path.assign(long_buffer.data(), long_len);
  }
  return StripTrailingBackslashes(std::move(full_path));
}

// Resolves symlinks/junctions/subst paths via the file or directory handle;
// empty result means the path could not be opened or resolved to a local path.
std::wstring ResolveFinalPath(const std::wstring& path) {
  const HANDLE handle = ::CreateFileW(
      path.c_str(), FILE_READ_ATTRIBUTES,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
      OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_BACKUP_SEMANTICS,
      nullptr);
  if (handle == INVALID_HANDLE_VALUE) {
    return std::wstring();
  }
  std::vector<wchar_t> buffer(32768, L'\0');
  const DWORD len = ::GetFinalPathNameByHandleW(
      handle, buffer.data(), static_cast<DWORD>(buffer.size()),
      FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
  ::CloseHandle(handle);
  if (len == 0 || len >= buffer.size()) {
    return std::wstring();
  }
  std::wstring final_path(buffer.data(), len);
  if (final_path.compare(0, 8, L"\\\\?\\UNC\\") == 0) {
    return std::wstring();
  }
  if (final_path.compare(0, 4, L"\\\\?\\") == 0) {
    final_path.erase(0, 4);
  }
  return StripTrailingBackslashes(std::move(final_path));
}

std::wstring ReadExeVersionString(const std::wstring& exe_path,
                                  const wchar_t* key) {
  DWORD unused = 0;
  const DWORD size = ::GetFileVersionInfoSizeW(exe_path.c_str(), &unused);
  if (size == 0) {
    return std::wstring();
  }
  std::vector<BYTE> data(size);
  if (!::GetFileVersionInfoW(exe_path.c_str(), 0, size, data.data())) {
    return std::wstring();
  }
  const std::wstring query =
      L"\\StringFileInfo\\040904e4\\" + std::wstring(key);
  wchar_t* value = nullptr;
  UINT value_len = 0;
  if (!::VerQueryValueW(data.data(), query.c_str(),
                        reinterpret_cast<LPVOID*>(&value), &value_len) ||
      value == nullptr) {
    return std::wstring();
  }
  return std::wstring(value);
}

// Mirrors path_provider_windows' _sanitizedDirectoryName so the native
// whitelist matches the Dart-side application cache directory exactly.
std::wstring SanitizeDirectoryComponent(const std::wstring& raw) {
  std::wstring out;
  out.reserve(raw.size());
  for (const wchar_t ch : raw) {
    switch (ch) {
      case L'<':
      case L'>':
      case L':':
      case L'"':
      case L'/':
      case L'\\':
      case L'|':
      case L'?':
      case L'*':
        out.push_back(L'_');
        break;
      default:
        out.push_back(ch);
    }
  }
  while (!out.empty() && ::iswspace(out.back())) {
    out.pop_back();
  }
  while (!out.empty() && out.back() == L'.') {
    out.pop_back();
  }
  if (out.size() > 255) {
    out.resize(255);
  }
  return out;
}

struct AllowedUpdateRoot {
  std::wstring raw_root;
  std::wstring final_root;
};

void AppendAllowedRootIfValid(const std::wstring& candidate,
                              std::vector<AllowedUpdateRoot>& out) {
  const std::wstring raw_root = NormalizeFullPath(candidate);
  if (raw_root.empty()) {
    return;
  }
  const DWORD attrs = ::GetFileAttributesW(raw_root.c_str());
  if (attrs == INVALID_FILE_ATTRIBUTES ||
      (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0 ||
      (attrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
    return;
  }
  const std::wstring final_root = ResolveFinalPath(raw_root);
  if (final_root.empty()) {
    return;
  }
  out.push_back(AllowedUpdateRoot{raw_root, final_root});
}

// Allowed staging roots: Windows portable mode next to the executable, and the
// standard per-user cache dir (%LOCALAPPDATA%\<Company>\<Product>\cache\updates).
// Existing root directories are canonicalized with ResolveFinalPath so parent
// junctions or subst drives work while symlinks inside updates\ are rejected.
std::vector<AllowedUpdateRoot> AllowedUpdateRoots() {
  std::vector<AllowedUpdateRoot> roots;
  std::vector<wchar_t> exe_buf(32768, L'\0');
  const DWORD exe_len = ::GetModuleFileNameW(
      nullptr, exe_buf.data(), static_cast<DWORD>(exe_buf.size()));
  if (exe_len == 0 || exe_len >= exe_buf.size()) {
    return roots;
  }
  const std::wstring exe_path(exe_buf.data(), exe_len);
  const std::wstring exe_dir = ParentDirectory(exe_path);
  if (!exe_dir.empty()) {
    AppendAllowedRootIfValid(exe_dir + L"\\portable\\data\\cache\\updates",
                             roots);
  }

  PWSTR local_app_data = nullptr;
  if (FAILED(::SHGetKnownFolderPath(
          FOLDERID_LocalAppData, 0, nullptr, &local_app_data)) ||
      local_app_data == nullptr) {
    return roots;
  }
  std::wstring base(local_app_data);
  ::CoTaskMemFree(local_app_data);

  const std::wstring company = SanitizeDirectoryComponent(
      ReadExeVersionString(exe_path, L"CompanyName"));
  std::wstring product = SanitizeDirectoryComponent(
      ReadExeVersionString(exe_path, L"ProductName"));
  if (product.empty()) {
    const std::wstring exe_name = BaseName(exe_path);
    const size_t dot = exe_name.find_last_of(L'.');
    product = dot == std::wstring::npos ? exe_name : exe_name.substr(0, dot);
  }
  if (!product.empty()) {
    if (!company.empty()) {
      base += L"\\" + company;
    }
    base += L"\\" + product + L"\\cache\\updates";
    AppendAllowedRootIfValid(base, roots);
  }
  return roots;
}

std::wstring ExtractRelativeSuffix(const std::wstring& full_path,
                                   const std::wstring& root) {
  if (root.empty() || full_path.size() <= root.size() + 1) {
    return std::wstring();
  }
  if (::_wcsnicmp(full_path.c_str(), root.c_str(), root.size()) != 0) {
    return std::wstring();
  }
  if (root.back() == L'\\') {
    return full_path.substr(root.size());
  }
  if (full_path[root.size()] != L'\\') {
    return std::wstring();
  }
  return full_path.substr(root.size() + 1);
}

bool HasReparsePointInsideRelativePath(const std::wstring& root,
                                       const std::wstring& relative_path) {
  std::wstring cursor = root;
  size_t start = 0;
  while (start < relative_path.size()) {
    const size_t sep = relative_path.find(L'\\', start);
    if (sep == std::wstring::npos) {
      // The terminal file component was already checked for reparse attributes.
      break;
    }
    const std::wstring segment = relative_path.substr(start, sep - start);
    if (segment.empty() || segment == L"." || segment == L"..") {
      return true;
    }
    if (!cursor.empty() && cursor.back() != L'\\') {
      cursor.push_back(L'\\');
    }
    cursor.append(segment);
    const DWORD attrs = ::GetFileAttributesW(cursor.c_str());
    if (attrs == INVALID_FILE_ATTRIBUTES ||
        (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0 ||
        (attrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
      return true;
    }
    start = sep + 1;
  }
  return false;
}

bool IsWithinAllowedRoot(const std::wstring& final_path,
                         const std::wstring& normalized_path,
                         const std::vector<AllowedUpdateRoot>& roots) {
  for (const AllowedUpdateRoot& root : roots) {
    const std::wstring final_rel =
        ExtractRelativeSuffix(final_path, root.final_root);
    if (final_rel.empty()) {
      continue;
    }
    std::wstring matched_base;
    std::wstring norm_rel =
        ExtractRelativeSuffix(normalized_path, root.raw_root);
    if (!norm_rel.empty()) {
      matched_base = root.raw_root;
    } else {
      norm_rel = ExtractRelativeSuffix(normalized_path, root.final_root);
      if (!norm_rel.empty()) {
        matched_base = root.final_root;
      }
    }
    if (norm_rel.empty() || !EqualsIgnoreCase(norm_rel, final_rel)) {
      continue;
    }
    if (HasReparsePointInsideRelativePath(matched_base, norm_rel)) {
      continue;
    }
    return true;
  }
  return false;
}

bool ValidateUpdaterFile(const std::wstring& path,
                         const wchar_t* expected_name,
                         const std::vector<AllowedUpdateRoot>& roots) {
  if (path.empty() || HasForbiddenPathChars(path)) {
    return false;
  }
  if (!EqualsIgnoreCase(BaseName(path), expected_name)) {
    return false;
  }
  const DWORD attrs = ::GetFileAttributesW(path.c_str());
  if (attrs == INVALID_FILE_ATTRIBUTES ||
      (attrs & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) != 0) {
    return false;
  }
  const std::wstring final_path = ResolveFinalPath(path);
  const std::wstring normalized = NormalizeFullPath(path);
  if (final_path.empty() || normalized.empty()) {
    return false;
  }
  return IsWithinAllowedRoot(final_path, normalized, roots);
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

std::wstring ResolveSystemExplorerPath() {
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
  path.append(L"explorer.exe");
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
  if (wide_path.empty() || HasForbiddenPathChars(wide_path) ||
      wide_path.find(L'"') != std::wstring::npos ||
      ::GetFileAttributesW(wide_path.c_str()) == INVALID_FILE_ATTRIBUTES) {
    return false;
  }
  const std::wstring explorer_path = ResolveSystemExplorerPath();
  if (explorer_path.empty()) {
    return false;
  }
  const std::wstring params = L"/select,\"" + wide_path + L"\"";
  const HINSTANCE handle = ::ShellExecuteW(
      hwnd_, L"open", explorer_path.c_str(), params.c_str(), nullptr,
      SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(handle) > 32;
}

flutter::EncodableMap AppUpdateChannelHandler::LaunchWindowsUpdater(
    const std::string& script_path,
    const std::string& config_path,
    bool elevate) const {
  const std::wstring wide_script = Utf16FromUtf8Strict(script_path);
  const std::wstring wide_config = Utf16FromUtf8Strict(config_path);
  if (wide_script.empty() || wide_config.empty()) {
    return MakeOutcome("failed", "Updater script or config path is empty or invalid.");
  }

  const std::vector<AllowedUpdateRoot> roots = AllowedUpdateRoots();
  if (!ValidateUpdaterFile(wide_script, kApplyScriptFileName, roots) ||
      !ValidateUpdaterFile(wide_config, kUpdatePlanFileName, roots)) {
    return MakeOutcome(
        "failed",
        "Updater files must be apply_update.ps1 and update_plan.json inside "
        "the app update staging directory.");
  }

  const std::wstring script_dir = ParentDirectory(wide_script);
  const std::wstring config_dir = ParentDirectory(wide_config);
  if (script_dir.empty() || !EqualsIgnoreCase(script_dir, config_dir)) {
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

  const std::wstring cmd_line = L"\"" + ps_path + L"\" " + args;
  STARTUPINFOW si{};
  si.cb = sizeof(si);
  PROCESS_INFORMATION pi{};

  // CreateProcessW may mutate the command-line buffer in place, so each
  // attempt gets a fresh mutable copy.
  std::vector<wchar_t> cmd_buffer(cmd_line.begin(), cmd_line.end());
  cmd_buffer.push_back(L'\0');
  BOOL started = ::CreateProcessW(
      ps_path.c_str(), cmd_buffer.data(), nullptr, nullptr, FALSE,
      DETACHED_PROCESS | CREATE_NO_WINDOW | CREATE_BREAKAWAY_FROM_JOB, nullptr,
      script_dir.c_str(), &si, &pi);
  if (!started) {
    // Retry without CREATE_BREAKAWAY_FROM_JOB if restricted by job object.
    std::vector<wchar_t> retry_buffer(cmd_line.begin(), cmd_line.end());
    retry_buffer.push_back(L'\0');
    started = ::CreateProcessW(
        ps_path.c_str(), retry_buffer.data(), nullptr, nullptr, FALSE,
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
