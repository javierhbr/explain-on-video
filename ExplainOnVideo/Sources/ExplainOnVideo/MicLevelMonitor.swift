import AVFoundation
import os

/// Lee el nivel del micrófono para el indicador visual. Funciona en paralelo a
/// la grabación (macOS permite varios lectores del mismo micrófono).
final class MicLevelMonitor: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "explainonvideo.nivelmic")
    private var input: AVCaptureDeviceInput?
    /// Último nivel medido en la cola del monitor; el hilo principal solo lo lee.
    private let level = OSAllocatedUnfairLock<Float>(initialState: -160)

    override init() {
        super.init()
        // El delegado es necesario para que la conexión publique niveles.
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
    }

    func use(deviceID: String?) {
        queue.async {
            let device = deviceID.flatMap { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .audio)
            guard let device, let newInput = try? AVCaptureDeviceInput(device: device) else { return }
            self.session.beginConfiguration()
            if let old = self.input { self.session.removeInput(old) }
            if self.session.canAddInput(newInput) {
                self.session.addInput(newInput)
                self.input = newInput
            }
            self.session.commitConfiguration()
        }
    }

    func start() { queue.async { if !self.session.isRunning { self.session.startRunning() } } }
    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
            self.level.withLock { $0 = -160 }
        }
    }

    /// Nivel medio en decibelios (-160 = silencio absoluto, 0 = máximo).
    /// Se calcula en la cola del monitor, así el hilo principal no toca la sesión
    /// mientras `use(deviceID:)` la reconfigura.
    var averagePowerDB: Float { level.withLock { $0 } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let db = connection.audioChannels.map(\.averagePowerLevel).max() ?? -160
        level.withLock { $0 = db }
    }
}
