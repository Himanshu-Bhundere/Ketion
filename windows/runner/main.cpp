#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <ole2.h>
#include <imm.h>
#include <shlobj.h>
#include <propkey.h>
#include <propvarutil.h>
#include <string>

#pragma comment(lib, "imm32.lib")

#include "flutter_window.h"
#include "utils.h"

constexpr wchar_t kKetionAppUserModelId[] = L"com.ketion.app";
constexpr wchar_t kKetionToastActivatorClsid[] =
    L"{2663b06e-8217-48f1-8318-77f6b7c0d297}";
constexpr CLSID kKetionToastActivatorGuid = {
    0x2663b06e,
    0x8217,
    0x48f1,
    {0x83, 0x18, 0x77, 0xf6, 0xb7, 0xc0, 0xd2, 0x97},
};

void RegisterKetionToastComServer(const wchar_t* exePath) {
  std::wstring commandLine = L"\"";
  commandLine += exePath;
  commandLine += L"\"";

  std::wstring clsidKeyPath = L"Software\\Classes\\CLSID\\";
  clsidKeyPath += kKetionToastActivatorClsid;
  clsidKeyPath += L"\\LocalServer32";

  HKEY clsidKey = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, clsidKeyPath.c_str(), 0, nullptr, 0,
                        KEY_WRITE, nullptr, &clsidKey, nullptr) ==
      ERROR_SUCCESS) {
    ::RegSetValueExW(
        clsidKey, nullptr, 0, REG_SZ,
        reinterpret_cast<const BYTE*>(commandLine.c_str()),
        static_cast<DWORD>((commandLine.size() + 1) * sizeof(wchar_t)));
    ::RegCloseKey(clsidKey);
  }
}

void RegisterKetionToastIdentity() {
  HRESULT identityResult =
      ::SetCurrentProcessExplicitAppUserModelID(kKetionAppUserModelId);
  if (FAILED(identityResult)) {
    ::OutputDebugStringW(
        L"Ketion: Failed to register Windows toast identity.\n");
    return;
  }

  wchar_t exePath[MAX_PATH];
  DWORD pathLen = ::GetModuleFileNameW(nullptr, exePath, MAX_PATH);
  if (pathLen == 0 || pathLen >= MAX_PATH) {
    ::OutputDebugStringW(
        L"Ketion: Failed to retrieve executable module file name.\n");
    return;
  }

  RegisterKetionToastComServer(exePath);

  PWSTR programsPath = nullptr;
  if (FAILED(::SHGetKnownFolderPath(
          FOLDERID_Programs, KF_FLAG_CREATE, nullptr, &programsPath))) {
    ::OutputDebugStringW(
        L"Ketion: Failed to retrieve Start Menu programs folder path.\n");
    return;
  }

  std::wstring shortcutPath(programsPath);
  ::CoTaskMemFree(programsPath);
  shortcutPath += L"\\Ketion.lnk";

  IShellLinkW* shellLink = nullptr;
  HRESULT hr = ::CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&shellLink));
  if (FAILED(hr)) {
    ::OutputDebugStringW(
        L"Ketion: Failed to create ShellLink instance.\n");
    return;
  }

  shellLink->SetPath(exePath);

  std::wstring exeDir(exePath);
  size_t lastSlash = exeDir.find_last_of(L"\\/");
  if (lastSlash != std::wstring::npos) {
    shellLink->SetWorkingDirectory(exeDir.substr(0, lastSlash).c_str());
  }

  IPropertyStore* propStore = nullptr;
  hr = shellLink->QueryInterface(IID_PPV_ARGS(&propStore));
  if (SUCCEEDED(hr)) {
    PROPVARIANT pv;
    hr = ::InitPropVariantFromString(kKetionAppUserModelId, &pv);
    if (SUCCEEDED(hr)) {
      hr = propStore->SetValue(PKEY_AppUserModel_ID, pv);
      if (FAILED(hr)) {
        ::OutputDebugStringW(
            L"Ketion: Failed to set AppUserModelID property on shortcut.\n");
      }
      ::PropVariantClear(&pv);
    } else {
      ::OutputDebugStringW(
          L"Ketion: Failed to initialize PropVariant from AppUserModelId string.\n");
    }

    PROPVARIANT pvClsid;
    hr = ::InitPropVariantFromCLSID(kKetionToastActivatorGuid, &pvClsid);
    if (SUCCEEDED(hr)) {
      hr = propStore->SetValue(PKEY_AppUserModel_ToastActivatorCLSID, pvClsid);
      if (FAILED(hr)) {
        ::OutputDebugStringW(
            L"Ketion: Failed to set ToastActivatorCLSID property on shortcut.\n");
      }
      ::PropVariantClear(&pvClsid);
    } else {
      ::OutputDebugStringW(
          L"Ketion: Failed to initialize PropVariant from ToastActivatorCLSID.\n");
    }

    hr = propStore->Commit();
    if (FAILED(hr)) {
      ::OutputDebugStringW(
          L"Ketion: Failed to commit property store on shortcut.\n");
    }
    propStore->Release();
  } else {
    ::OutputDebugStringW(
        L"Ketion: Failed to query IPropertyStore on shortcut.\n");
  }

  IPersistFile* persistFile = nullptr;
  hr = shellLink->QueryInterface(IID_PPV_ARGS(&persistFile));
  if (SUCCEEDED(hr)) {
    hr = persistFile->Save(shortcutPath.c_str(), TRUE);
    if (FAILED(hr)) {
      ::OutputDebugStringW(
          L"Ketion: Failed to save shortcut to Start Menu.\n");
    }
    persistFile->Release();
  } else {
    ::OutputDebugStringW(
        L"Ketion: Failed to query IPersistFile on shortcut.\n");
  }

  shellLink->Release();
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize OLE (and COM in apartment-threaded mode), so that drag-and-drop
  // (RegisterDragDrop) and COM are available for use in the application and
  // desktop_drop plugin.
  ::OleInitialize(nullptr);

  RegisterKetionToastIdentity();

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  HANDLE instance_mutex = ::CreateMutexW(nullptr, TRUE, L"Local\\KetionSingleInstanceMutex");
  if (instance_mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND existing_hwnd = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"ketion");
    if (existing_hwnd != nullptr) {
      if (!command_line_arguments.empty()) {
        std::string payload;
        for (const auto& arg : command_line_arguments) {
          if (!payload.empty()) payload += "\n";
          payload += arg;
        }
        COPYDATASTRUCT cds{};
        cds.dwData = 0x4B455449;  // 'KETI'
        cds.cbData = static_cast<DWORD>(payload.size());
        cds.lpData = payload.data();
        ::SendMessageW(existing_hwnd, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&cds));
      }
      if (::IsIconic(existing_hwnd)) {
        ::ShowWindow(existing_hwnd, SW_RESTORE);
      } else if (!::IsWindowVisible(existing_hwnd)) {
        ::ShowWindow(existing_hwnd, SW_SHOW);
      }
      ::SetForegroundWindow(existing_hwnd);
      ::CloseHandle(instance_mutex);
      ::OleUninitialize();
      return EXIT_SUCCESS;
    }
  }

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(command_line_arguments);

  FlutterWindow window(project);
  window.SetInitialArguments(std::move(command_line_arguments));
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"ketion", origin, size)) {
    if (instance_mutex != nullptr) {
      ::ReleaseMutex(instance_mutex);
      ::CloseHandle(instance_mutex);
    }
    ::OleUninitialize();
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    if ((msg.message == WM_KEYDOWN || msg.message == WM_SYSKEYDOWN) &&
        (msg.wParam == VK_BACK || msg.wParam == VK_DELETE)) {
      HWND targetHwnd = msg.hwnd;
      if (targetHwnd) {
        HIMC hImc = ::ImmGetContext(targetHwnd);
        if (hImc) {
          ::ImmNotifyIME(hImc, NI_COMPOSITIONSTR, CPS_CANCEL, 0);
          ::ImmReleaseContext(targetHwnd, hImc);
        }
      }
    }
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  if (instance_mutex != nullptr) {
    ::ReleaseMutex(instance_mutex);
    ::CloseHandle(instance_mutex);
  }
  ::OleUninitialize();
  return EXIT_SUCCESS;
}
