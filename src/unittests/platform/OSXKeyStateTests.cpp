/*
 * Deskflow -- mouse and keyboard sharing utility
 * SPDX-FileCopyrightText: (C) 2025 Chris Rizzitello <sithlord48@gmail.com>
 * SPDX-FileCopyrightText: (C) 2012 - 2016 Synergy App Ltd
 * SPDX-FileCopyrightText: (C) 2011 Nick Bolton
 * SPDX-License-Identifier: GPL-2.0-only WITH LicenseRef-OpenSSL-Exception
 */

#include "OSXKeyStateTests.h"

#include "base/EventQueue.h"

#define SHIFT_ID_L kKeyShift_L
#define SHIFT_ID_R kKeyShift_R
#define SHIFT_BUTTON 57
#define A_CHAR_ID 0x00000061
#define A_CHAR_BUTTON 001

void OSXKeyStateTests::initTestCase()
{
  m_arch.init();
  m_log.setFilter(LogLevel::Level::Verbose);
}

void OSXKeyStateTests::mapModifiersFromOSX_OSXMask()
{
  deskflow::KeyMap keyMap;
  EventQueue eventQueue;
  OSXKeyState keyState(&eventQueue, keyMap, {"en"}, true);

  KeyModifierMask outMask = 0;

  uint32_t shiftMask = 0 | kCGEventFlagMaskShift;
  outMask = keyState.mapModifiersFromOSX(shiftMask);
  QCOMPARE(outMask, KeyModifierShift);

  uint32_t ctrlMask = 0 | kCGEventFlagMaskControl;
  outMask = keyState.mapModifiersFromOSX(ctrlMask);
  QCOMPARE(outMask, KeyModifierControl);

  uint32_t altMask = 0 | kCGEventFlagMaskAlternate;
  outMask = keyState.mapModifiersFromOSX(altMask);
  QCOMPARE(outMask, KeyModifierAlt);

  uint32_t cmdMask = 0 | kCGEventFlagMaskCommand;
  outMask = keyState.mapModifiersFromOSX(cmdMask);
  QCOMPARE(outMask, KeyModifierSuper);

  uint32_t capsMask = 0 | kCGEventFlagMaskAlphaShift;
  outMask = keyState.mapModifiersFromOSX(capsMask);
  QCOMPARE(outMask, KeyModifierCapsLock);

  uint32_t numMask = 0 | kCGEventFlagMaskNumericPad;
  outMask = keyState.mapModifiersFromOSX(numMask);
  QCOMPARE(outMask, KeyModifierNumLock);
}

void OSXKeyStateTests::removeCapsLock_data()
{
  QTest::addColumn<KeyID>("id");
  QTest::addColumn<KeyModifierMask>("mask");
  QTest::addColumn<KeyID>("expectedId");
  QTest::addColumn<KeyModifierMask>("expectedMask");

  const KeyModifierMask caps = KeyModifierCapsLock;
  const KeyModifierMask shift = KeyModifierShift;

  QTest::newRow("caps lock off, lower") << KeyID('q') << KeyModifierMask(0) << KeyID('q') << KeyModifierMask(0);
  QTest::newRow("caps lock off, upper") << KeyID('Q') << shift << KeyID('Q') << shift;
  QTest::newRow("caps lock") << KeyID('Q') << caps << KeyID('q') << KeyModifierMask(0);
  // windows and x11 servers send the lower case letter for caps lock plus shift
  QTest::newRow("caps lock and shift, lower") << KeyID('q') << KeyModifierMask(caps | shift) << KeyID('Q') << shift;
  // mac servers send the upper case letter for caps lock plus shift
  QTest::newRow("caps lock and shift, upper") << KeyID('Q') << KeyModifierMask(caps | shift) << KeyID('Q') << shift;
  QTest::newRow("caps lock, not a letter") << KeyID('1') << caps << KeyID('1') << KeyModifierMask(0);
  QTest::newRow("caps lock, other modifiers")
      << KeyID('C') << KeyModifierMask(caps | KeyModifierSuper) << KeyID('c') << KeyModifierSuper;
}

void OSXKeyStateTests::removeCapsLock()
{
  QFETCH(KeyID, id);
  QFETCH(KeyModifierMask, mask);
  QFETCH(KeyID, expectedId);
  QFETCH(KeyModifierMask, expectedMask);

  OSXKeyState::removeCapsLock(id, mask);

  QCOMPARE(id, expectedId);
  QCOMPARE(mask, expectedMask);
}

void OSXKeyStateTests::parseSymbolicHotKey_data()
{
  // entries as stored in the AppleSymbolicHotKeys dictionary of com.apple.symbolichotkeys
  QTest::addColumn<QString>("entries");
  QTest::addColumn<bool>("expectedFound");
  QTest::addColumn<int>("expectedKey");
  QTest::addColumn<qulonglong>("expectedModifiers");

  const auto entry = [](const char *id, const char *enabled, int key, qulonglong modifiers) {
    return QStringLiteral("<key>%1</key><dict><key>enabled</key>%2<key>value</key><dict>"
                          "<key>parameters</key><array><integer>32</integer><integer>%3</integer>"
                          "<integer>%4</integer></array><key>type</key><string>standard</string></dict></dict>")
        .arg(QLatin1String(id), QLatin1String(enabled))
        .arg(key)
        .arg(modifiers);
  };

  const qulonglong control = kCGEventFlagMaskControl;
  const qulonglong option = kCGEventFlagMaskAlternate;

  QTest::newRow("control space") << entry("60", "<integer>1</integer>", kVK_Space, control) << true << int(kVK_Space)
                                 << control;
  QTest::newRow("enabled as boolean") << entry("60", "<true/>", kVK_Space, control) << true << int(kVK_Space)
                                      << control;
  QTest::newRow("two modifiers") << entry("60", "<integer>1</integer>", kVK_Space, control | option) << true
                                 << int(kVK_Space) << (control | option);
  QTest::newRow("disabled") << entry("60", "<integer>0</integer>", kVK_Space, control) << false << 0 << 0ULL;
  QTest::newRow("missing") << entry("61", "<integer>1</integer>", kVK_Space, control) << false << 0 << 0ULL;
  QTest::newRow("no key") << entry("60", "<integer>1</integer>", 65535, control) << false << 0 << 0ULL;
  QTest::newRow("fn modifier") << entry("60", "<integer>1</integer>", kVK_Space, control | kCGEventFlagMaskSecondaryFn)
                               << false << 0 << 0ULL;
}

void OSXKeyStateTests::parseSymbolicHotKey()
{
  QFETCH(QString, entries);
  QFETCH(bool, expectedFound);
  QFETCH(int, expectedKey);
  QFETCH(qulonglong, expectedModifiers);

  const QByteArray xml = QStringLiteral("<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict>%1"
                                        "</dict></plist>")
                             .arg(entries)
                             .toUtf8();
  CFDataRef data = CFDataCreate(nullptr, reinterpret_cast<const UInt8 *>(xml.constData()), xml.size());
  auto hotKeys =
      (CFDictionaryRef)CFPropertyListCreateWithData(nullptr, data, kCFPropertyListImmutable, nullptr, nullptr);
  CFRelease(data);
  QVERIFY(hotKeys != nullptr);

  OSXKeyState::SymbolicHotKey hotKey;
  const bool found = OSXKeyState::parseSymbolicHotKey(hotKeys, 60, hotKey);
  CFRelease(hotKeys);

  QCOMPARE(found, expectedFound);
  if (expectedFound) {
    QCOMPARE(int(hotKey.virtualKey), expectedKey);
    QCOMPARE(qulonglong(hotKey.modifiers), expectedModifiers);
  }
}

void OSXKeyStateTests::fakePollShift()
{
  deskflow::KeyMap keyMap;
  EventQueue eventQueue;
  OSXKeyState keyState(&eventQueue, keyMap, {"en"}, true);
  keyState.updateKeyMap();

  keyState.fakeKeyDown(SHIFT_ID_L, 0, 1, "en");
  QVERIFY(isKeyPressed(keyState, SHIFT_BUTTON));

  keyState.fakeKeyUp(1);
  QVERIFY(!isKeyPressed(keyState, SHIFT_BUTTON));

  keyState.fakeKeyDown(SHIFT_ID_R, 0, 2, "en");
  QVERIFY(isKeyPressed(keyState, SHIFT_BUTTON));

  keyState.fakeKeyUp(2);
  QVERIFY(!isKeyPressed(keyState, SHIFT_BUTTON));
}

void OSXKeyStateTests::fakePollChar()
{
  deskflow::KeyMap keyMap;
  EventQueue eventQueue;
  OSXKeyState keyState(&eventQueue, keyMap, {"en"}, true);
  keyState.updateKeyMap();

  keyState.fakeKeyDown(A_CHAR_ID, 0, 1, "en");
  QVERIFY(isKeyPressed(keyState, A_CHAR_BUTTON));

  keyState.fakeKeyUp(1);
  QVERIFY(!isKeyPressed(keyState, A_CHAR_BUTTON));

  // HACK: delete the key in case it was typed into a text editor.
  // we should really set focus to an invisible window.
  keyState.fakeKeyDown(kKeyBackSpace, 0, 2, "en");
  keyState.fakeKeyUp(2);
}

void OSXKeyStateTests::fakePollCharWithModifier()
{
  deskflow::KeyMap keyMap;
  EventQueue eventQueue;
  OSXKeyState keyState(&eventQueue, keyMap, {"en"}, true);
  keyState.updateKeyMap();

  keyState.fakeKeyDown(A_CHAR_ID, KeyModifierShift, 1, "en");
  QVERIFY(isKeyPressed(keyState, A_CHAR_BUTTON));

  keyState.fakeKeyUp(1);
  QVERIFY(!isKeyPressed(keyState, A_CHAR_BUTTON));

  // HACK: delete the key in case it was typed into a text editor.
  // we should really set focus to an invisible window.
  keyState.fakeKeyDown(kKeyBackSpace, 0, 2, "en");
  keyState.fakeKeyUp(2);
}

bool OSXKeyStateTests::isKeyPressed(const OSXKeyState &keyState, KeyButton button)
{
  // HACK: allow os to realize key state changes.
  Arch::sleep(.2);

  IKeyState::KeyButtonSet pressed;
  keyState.pollPressedKeys(pressed);

  IKeyState::KeyButtonSet::const_iterator it;
  for (it = pressed.begin(); it != pressed.end(); ++it) {
    LOG_DEBUG("checking key %d", *it);
    if (*it == button) {
      return true;
    }
  }
  return false;
}

QTEST_MAIN(OSXKeyStateTests)
