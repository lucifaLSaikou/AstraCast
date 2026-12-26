#include "windows_notifier.h"

#include <windows.h>
#include <roapi.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <wrl.h>
#include <wrl/wrappers/corewrappers.h>
#include <windows.data.xml.dom.h>
#include <windows.ui.notifications.h>

#include <chrono>
#include <mutex>
#include <string>
#include <unordered_map>

using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Wrappers::HString;
using Microsoft::WRL::Wrappers::HStringReference;

namespace astracast_win {

namespace {

constexpr wchar_t kAppUserModelId[] = L"com.astracast.astracast";
constexpr wchar_t kDisplayName[] = L"AstraCast 星穹映界";

std::mutex g_dedupeMu;
std::unordered_map<std::string, int64_t> g_recentNotices;

std::wstring Utf8ToWide(const std::string& input) {
  if (input.empty()) return L"";
  int len = MultiByteToWideChar(CP_UTF8, 0, input.data(), static_cast<int>(input.size()), nullptr, 0);
  if (len <= 0) return L"";
  std::wstring out(len, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, input.data(), static_cast<int>(input.size()), out.data(), len);
  return out;
}

std::wstring EscapeXml(const std::wstring& s) {
  std::wstring out;
  out.reserve(s.size() + 16);
  for (wchar_t c : s) {
    switch (c) {
      case L'&': out += L"&amp;"; break;
      case L'<': out += L"&lt;"; break;
      case L'>': out += L"&gt;"; break;
      case L'"': out += L"&quot;"; break;
      case L'\'': out += L"&apos;"; break;
      default: out.push_back(c); break;
    }
  }
  return out;
}

bool ShouldSkipDuplicate(const std::string& id, const std::string& title, const std::string& body) {
  auto nowMs = std::chrono::duration_cast<std::chrono::milliseconds>(
      std::chrono::steady_clock::now().time_since_epoch()).count();
  std::string key = id.empty() ? (title + "|" + body) : id;

  std::lock_guard<std::mutex> lk(g_dedupeMu);
  auto it = g_recentNotices.find(key);
  if (it != g_recentNotices.end() && (nowMs - it->second) < 3500) {
    return true;
  }
  g_recentNotices[key] = nowMs;
  if (g_recentNotices.size() > 64) {
    for (auto p = g_recentNotices.begin(); p != g_recentNotices.end();) {
      if (nowMs - p->second > 10000) p = g_recentNotices.erase(p);
      else ++p;
    }
  }
  return false;
}

} // namespace

void EnsureAppUserModelIdRegistered() {
  SetCurrentProcessExplicitAppUserModelID(kAppUserModelId);

  HKEY hKey = nullptr;
  std::wstring subKey = L"Software\\Classes\\AppUserModelId\\";
  subKey += kAppUserModelId;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, subKey.c_str(), 0, nullptr,
                      REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, nullptr, &hKey, nullptr) == ERROR_SUCCESS) {
    DWORD bytes = static_cast<DWORD>((wcslen(kDisplayName) + 1) * sizeof(wchar_t));
    RegSetValueExW(hKey, L"DisplayName", 0, REG_SZ,
                   reinterpret_cast<const BYTE*>(kDisplayName), bytes);
    DWORD showInSettings = 1;
    RegSetValueExW(hKey, L"ShowInSettings", 0, REG_DWORD,
                   reinterpret_cast<const BYTE*>(&showInSettings), sizeof(showInSettings));
    RegCloseKey(hKey);
  }
}

bool ShowWindowsToastNotice(const std::string& id, const std::string& title, const std::string& body) {
  if (ShouldSkipDuplicate(id, title, body)) {
    return true;
  }
  EnsureAppUserModelIdRegistered();

  HRESULT initHr = RoInitialize(RO_INIT_MULTITHREADED);
  bool needUninit = (initHr == S_OK || initHr == S_FALSE);

  bool ok = false;
  do {
    std::wstring wTitle = EscapeXml(Utf8ToWide(title));
    std::wstring wBody = EscapeXml(Utf8ToWide(body));
    std::wstring xml =
        L"<toast><visual><binding template=\"ToastGeneric\">"
        L"<text>" + wTitle + L"</text>"
        L"<text>" + wBody + L"</text>"
        L"</binding></visual></toast>";

    ComPtr<ABI::Windows::Data::Xml::Dom::IXmlDocument> doc;
    HRESULT hr = Windows::Foundation::ActivateInstance(
        HStringReference(RuntimeClass_Windows_Data_Xml_Dom_XmlDocument).Get(),
        &doc);
    if (FAILED(hr) || !doc) break;

    ComPtr<ABI::Windows::Data::Xml::Dom::IXmlDocumentIO> docIo;
    hr = doc.As(&docIo);
    if (FAILED(hr) || !docIo) break;

    hr = docIo->LoadXml(HStringReference(xml.c_str()).Get());
    if (FAILED(hr)) break;

    ComPtr<ABI::Windows::UI::Notifications::IToastNotificationManagerStatics> mgr;
    hr = Windows::Foundation::GetActivationFactory(
        HStringReference(RuntimeClass_Windows_UI_Notifications_ToastNotificationManager).Get(),
        &mgr);
    if (FAILED(hr) || !mgr) break;

    ComPtr<ABI::Windows::UI::Notifications::IToastNotifier> notifier;
    hr = mgr->CreateToastNotifierWithId(HStringReference(kAppUserModelId).Get(), &notifier);
    if (FAILED(hr) || !notifier) break;

    ComPtr<ABI::Windows::UI::Notifications::IToastNotificationFactory> factory;
    hr = Windows::Foundation::GetActivationFactory(
        HStringReference(RuntimeClass_Windows_UI_Notifications_ToastNotification).Get(),
        &factory);
    if (FAILED(hr) || !factory) break;

    ComPtr<ABI::Windows::UI::Notifications::IToastNotification> toast;
    hr = factory->CreateToastNotification(doc.Get(), &toast);
    if (FAILED(hr) || !toast) break;

    hr = notifier->Show(toast.Get());
    ok = SUCCEEDED(hr);
  } while (false);

  if (needUninit) {
    RoUninitialize();
  }
  return ok;
}

bool OpenWindowsNotificationSettings() {
  HINSTANCE res = ShellExecuteW(nullptr, L"open", L"ms-settings:notifications", nullptr, nullptr, SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(res) > 32;
}

} // namespace astracast_win
