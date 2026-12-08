import CoreMediaIO
import Foundation

let providerSource = CameraProviderSource(configuration: .fromBundle())
CMIOExtensionProvider.startService(provider: providerSource.provider)
CFRunLoopRun()
