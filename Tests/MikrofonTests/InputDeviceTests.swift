import CoreAudio
import XCTest
@testable import Mikrofon

final class InputDeviceTests: XCTestCase {
    private let headset = InputDevice(id: "bt", name: "Headset", transport: kAudioDeviceTransportTypeBluetooth)
    private let builtIn = InputDevice(id: "internal", name: "Laptop", transport: kAudioDeviceTransportTypeBuiltIn)
    private let webcam = InputDevice(id: "usb", name: "Webcam", transport: kAudioDeviceTransportTypeUSB)
    private let phone = InputDevice(id: "phone", name: "Phone", transport: kAudioDeviceTransportTypeContinuityCaptureWireless)

    func testDockedMacKeepsHeadsetOutOfCapture() throws {
        let inputs = InputDevices(devices: [phone, headset, builtIn, webcam], defaultUID: headset.id, lidClosed: true)
        XCTAssertEqual(try inputs.select(nil), webcam)
        XCTAssertThrowsError(try inputs.select(builtIn.id))
        XCTAssertEqual(try inputs.select(headset.id), headset)
    }

    func testLidOpenChoosesInternalMicBeforeOtherAlternatives() throws {
        let inputs = InputDevices(devices: [headset, webcam, phone, builtIn], defaultUID: headset.id, lidClosed: false)
        XCTAssertEqual(try inputs.select(nil), builtIn)
        XCTAssertEqual(try inputs.select(webcam.id), webcam)
    }

    func testPreservesWiredSystemInputWhenAvailable() throws {
        let inputs = InputDevices(devices: [builtIn, headset, webcam], defaultUID: webcam.id, lidClosed: false)
        XCTAssertEqual(try inputs.select(nil), webcam)
        XCTAssertEqual(try inputs.select(builtIn.id), builtIn)
    }

    func testNeverFallsBackToHeadsetOrPhone() {
        let ble = InputDevice(id: "ble", name: "BLE", transport: kAudioDeviceTransportTypeBluetoothLE)
        let virtual = InputDevice(id: "virt", name: "Mix", transport: kAudioDeviceTransportTypeVirtual)
        let inputs = InputDevices(devices: [builtIn, headset, phone, ble, virtual], defaultUID: headset.id, lidClosed: true)
        XCTAssertThrowsError(try inputs.select(nil))
        XCTAssertThrowsError(try inputs.select(webcam.id))
        XCTAssertEqual(try inputs.select(ble.id), ble)
        XCTAssertTrue(ble.bluetooth)
    }

    func testDisconnectedDeviceRequiresAnExplicitNewSelection() {
        let inputs = InputDevices(devices: [builtIn], defaultUID: builtIn.id, lidClosed: false)
        XCTAssertThrowsError(try inputs.select(webcam.id))
        XCTAssertThrowsError(try InputDevices(devices: [], defaultUID: nil, lidClosed: false).select(nil))
    }

    func testOldSettingsSelectAutomaticAndDeviceChoicePersists() throws {
        var old = Preferences()
        old.dictionary = "Existing dictionary"
        old.cleanup = .ai
        let data = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("microphoneUID"))
        var upgraded = try JSONDecoder().decode(Preferences.self, from: data)
        XCTAssertNil(upgraded.microphoneUID)
        XCTAssertEqual(upgraded.dictionary, old.dictionary)
        XCTAssertEqual(upgraded.cleanup, .ai)
        upgraded.microphoneUID = webcam.id
        let saved = try JSONEncoder().encode(upgraded)
        XCTAssertEqual(try JSONDecoder().decode(Preferences.self, from: saved).microphoneUID, webcam.id)
    }
}
