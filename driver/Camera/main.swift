// Kiyo Pro: a system camera every app can pick. It reads the real Razer Kiyo, cleans the picture and
// publishes it. Camera controls (focus, exposure) stay with kiyoctl; this file never touches firmware.
import Foundation
import CoreMediaIO

if SelfCheck.denyDebugger() { NSLog("kiyo: a debugger was attached at launch") }
let providerSource = ProviderSource(clientQueue: nil)
CMIOExtensionProvider.startService(provider: providerSource.provider)
CFRunLoopRun()
