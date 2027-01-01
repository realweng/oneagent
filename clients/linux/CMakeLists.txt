cmake_minimum_required(VERSION 3.21)

set(ONEAGENT_VERSION "0.1.0" CACHE STRING "OneAgent package version")
project(OneAgentLinux VERSION ${ONEAGENT_VERSION} LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_AUTOMOC ON)
set(CMAKE_AUTORCC ON)
set(CMAKE_AUTOUIC ON)
set(CMAKE_INCLUDE_CURRENT_DIR ON)

# Qt 6 is linked dynamically on purpose (LGPL v3 compliance, see NOTICE.md).
# Never pass -static or link Qt6 static archives for OneAgent Linux packages.
option(ONEAGENT_WERROR "Treat compiler warnings as errors" OFF)

find_package(Qt6 6.5 REQUIRED COMPONENTS Core Gui Widgets Quick QuickControls2 QuickWidgets Qml Network LinguistTools)

if(NOT Qt6_VERSION VERSION_GREATER_EQUAL 6.5)
  message(FATAL_ERROR "OneAgent Linux requires Qt >= 6.5, found ${Qt6_VERSION}")
endif()

# QTermWidget (Qt 6 port). Distros expose different CMake target names, so support the
# upstream package first, then pkg-config, then a manual header/library lookup.
find_package(QTermWidget6 QUIET)
if(TARGET QTermWidget6::QTermWidget6)
  set(ONEAGENT_QTERMWIDGET_TARGET QTermWidget6::QTermWidget6)
elseif(TARGET QTermWidget6)
  set(ONEAGENT_QTERMWIDGET_TARGET QTermWidget6)
elseif(TARGET qtermwidget6)
  set(ONEAGENT_QTERMWIDGET_TARGET qtermwidget6)
else()
  find_package(PkgConfig QUIET)
  if(PkgConfig_FOUND)
    pkg_check_modules(QTERMWIDGET6 QUIET IMPORTED_TARGET qtermwidget6)
  endif()
  if(TARGET PkgConfig::QTERMWIDGET6)
    set(ONEAGENT_QTERMWIDGET_TARGET PkgConfig::QTERMWIDGET6)
  else()
    find_path(QTERMWIDGET_INCLUDE_DIR
      NAMES qtermwidget.h QTermWidget
      PATH_SUFFIXES qtermwidget6 qtermwidget
    )
    find_library(QTERMWIDGET_LIBRARY NAMES qtermwidget6 qtermwidget)
    if(NOT QTERMWIDGET_INCLUDE_DIR OR NOT QTERMWIDGET_LIBRARY)
      message(FATAL_ERROR
        "QTermWidget for Qt 6 was not found.\n"
        "Install the Qt 6 QTermWidget development package (for example qtermwidget6-dev / qtermwidget-qt6-devel) "
        "or pass -DQTERMWIDGET_INCLUDE_DIR=... -DQTERMWIDGET_LIBRARY=... to CMake.")
    endif()
    add_library(oneagent_qtermwidget INTERFACE)
    target_include_directories(oneagent_qtermwidget INTERFACE ${QTERMWIDGET_INCLUDE_DIR})
    target_link_libraries(oneagent_qtermwidget INTERFACE ${QTERMWIDGET_LIBRARY})
    set(ONEAGENT_QTERMWIDGET_TARGET oneagent_qtermwidget)
  endif()
endif()

set(ONEAGENT_SOURCES
  src/main.cpp
  src/AppController.cpp
  src/AppController.h
  src/DaemonLauncher.cpp
  src/DaemonLauncher.h
  src/Diagnostics.cpp
  src/Diagnostics.h
  src/MainWindow.cpp
  src/MainWindow.h
  src/TerminalPanel.cpp
  src/TerminalPanel.h
  src/ThemeTokens.cpp
  src/ThemeTokens.h
  src/UdsIpcClient.cpp
  src/UdsIpcClient.h
)

qt_add_executable(oneagent-linux
  ${ONEAGENT_SOURCES}
)

target_compile_definitions(oneagent-linux PRIVATE
  ONEAGENT_LINUX_VERSION="${PROJECT_VERSION}"
  QT_NO_KEYWORDS
)

if(ONEAGENT_WERROR)
  target_compile_options(oneagent-linux PRIVATE -Wall -Wextra -Wpedantic -Werror)
else()
  target_compile_options(oneagent-linux PRIVATE -Wall -Wextra)
endif()

target_link_libraries(oneagent-linux PRIVATE
  Qt6::Core
  Qt6::Gui
  Qt6::Widgets
  Qt6::Quick
  Qt6::QuickControls2
  Qt6::QuickWidgets
  Qt6::Qml
  Qt6::Network
  ${ONEAGENT_QTERMWIDGET_TARGET}
)

# QML files are embedded as qrc:/qml/<name>.qml and loaded by QQuickWidget.
qt_add_resources(oneagent-linux "oneagent_qml"
  PREFIX "/qml"
  BASE "qml"
  FILES
    qml/Main.qml
    qml/Sidebar.qml
    qml/Conversation.qml
    qml/ApprovalCard.qml
    qml/Composer.qml
    qml/Inspector.qml
    qml/SettingsSheet.qml
    qml/ActionButton.qml
    qml/Icon.qml
    qml/Chip.qml
    qml/IconButton.qml
    qml/NavTab.qml
    qml/SearchField.qml
    qml/SegmentButton.qml
    qml/SidebarNavItem.qml
    qml/AppTextField.qml
    qml/SettingsCard.qml
    qml/ApprovalsPage.qml
    qml/WorktreesPage.qml
    qml/NewThreadDialog.qml
    qml/WindowButton.qml
)

# Brand icon embedded for the window/tray icon fallback and QML brand anchors.
set(ONEAGENT_BRAND_ICON_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../docs/designs/brand/kit/png")
if(EXISTS "${ONEAGENT_BRAND_ICON_DIR}/app-icon-128.png")
  qt_add_resources(oneagent-linux "oneagent_brand"
    PREFIX "/brand"
    BASE "${ONEAGENT_BRAND_ICON_DIR}"
    FILES "${ONEAGENT_BRAND_ICON_DIR}/app-icon-128.png"
  )
endif()

# Compile zh_CN / en_US .ts files at build time and embed the .qm under qrc:/i18n/.
qt_add_translations(oneagent-linux
  TS_FILES
    translations/oneagent_en_US.ts
    translations/oneagent_zh_CN.ts
  RESOURCE_PREFIX "/i18n"
)

if(NOT WIN32)
  # Keep Qt 6 as shared library dependencies; fail the configure step if somebody
  # accidentally points CMake at static Qt archives.
  if(TARGET Qt6::Core)
    get_target_property(_qt6_core_type Qt6::Core TYPE)
    if(_qt6_core_type STREQUAL "STATIC_LIBRARY")
      message(FATAL_ERROR "Qt6::Core is static; OneAgent Linux requires dynamically linked Qt 6 (LGPL v3).")
    endif()
  endif()
endif()

include(GNUInstallDirs)
install(TARGETS oneagent-linux RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
install(FILES packaging/oneagent.desktop DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
set(ONEAGENT_ICON_SOURCE "${CMAKE_CURRENT_SOURCE_DIR}/../../docs/designs/brand/kit/png/app-icon-256.png")
if(EXISTS "${ONEAGENT_ICON_SOURCE}")
  install(FILES "${ONEAGENT_ICON_SOURCE}"
    DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/hicolor/256x256/apps
    RENAME oneagent.png)
endif()
install(FILES NOTICE.md DESTINATION ${CMAKE_INSTALL_DATADIR}/doc/oneagent)

# Linux desktop executable properties.
set_target_properties(oneagent-linux PROPERTIES
  OUTPUT_NAME "oneagent-linux"
  MACOSX_BUNDLE OFF
  WIN32_EXECUTABLE OFF
)
