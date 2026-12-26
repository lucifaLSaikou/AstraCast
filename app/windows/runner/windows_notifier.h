#pragma once

#include <string>

namespace astracast_win {

void EnsureAppUserModelIdRegistered();
bool ShowWindowsToastNotice(const std::string& id, const std::string& title, const std::string& body);
bool OpenWindowsNotificationSettings();

} // namespace astracast_win
