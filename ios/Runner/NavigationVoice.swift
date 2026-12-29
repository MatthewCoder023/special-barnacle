import AVFoundation
import Flutter

/// Only active prompts own the audio session. Flutter decides which maneuver
/// is current after an interruption, so no native queue of directions is needed.
@MainActor
final class NavigationVoice: NSObject, AVSpeechSynthesizerDelegate {
  static func register(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "ph.evyahe/navigation_voice", binaryMessenger: messenger)
    let voice = NavigationVoice()
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "speak":
        guard let text = call.arguments as? String, !text.isEmpty else {
          result(false)
          return
        }
        voice.speak(text, result: result)
      case "stop":
        voice.stop()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private let audio = AVAudioSession.sharedInstance()
  private var speech: AVSpeechSynthesizer?
  private var current: AVSpeechUtterance?
  private var reply: FlutterResult?
  private var deadline: DispatchWorkItem?
  private var interrupted = false

  private var observers: [NSObjectProtocol] = []

  override init() {
    super.init()
    #if compiler(>=6.4)
    if #available(iOS 27.0, *) {
      observe(AVAudioSession.didBecomeInactiveNotification) { voice, note in
        let context = note.userInfo?[AVAudioSession.deactivationContextKey]
          as? AVAudioSession.DeactivationContext
        if context?.interruptionContext != nil { voice.beginInterruption() }
      }
      observe(AVAudioSession.resumptionRecommendationNotification) { voice, note in
        let context = note.userInfo?[AVAudioSession.resumptionContextKey]
          as? AVAudioSession.ResumptionContext
        voice.endInterruption(resume: context?.recommendation == .shouldResume)
      }
    } else {
      observeInterruption()
    }
    #else
    observeInterruption()
    #endif
    observe(AVAudioSession.routeChangeNotification) { voice, note in
      if let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
        AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable {
        voice.stop()
      }
    }
    observe(AVAudioSession.mediaServicesWereResetNotification) { voice, _ in
      voice.finish("busy")
      voice.speech = nil
    }
  }

  // Route changes can arrive off the main thread. Serialize them with
  // Flutter calls and completion callbacks before touching the synthesizer.
  private func observe(
    _ name: Notification.Name, handler: @escaping (NavigationVoice, Notification) -> Void
  ) {
    observers.append(NotificationCenter.default.addObserver(
      forName: name, object: audio, queue: .main
    ) { [weak self] note in
      if let self { handler(self, note) }
    })
  }

  deinit {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
  }

  private func observeInterruption() {
    observe(AVAudioSession.interruptionNotification) { voice, note in
      guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
      switch AVAudioSession.InterruptionType(rawValue: raw) {
      case .began: voice.beginInterruption()
      case .ended:
        let flags = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        let options = AVAudioSession.InterruptionOptions(rawValue: flags)
        voice.endInterruption(resume: options.contains(.shouldResume))
      default: break
      }
    }
  }

  func speak(_ text: String, result: @escaping FlutterResult) {
    if interrupted {
      // Supersede the prior request without retaining either instruction.
      reply?(true)
      reply = result
      return
    }
    stop()
    guard let voice = AVSpeechSynthesisVoice(language: "en-US") else {
      result(false)
      return
    }
    do {
      try audio.setCategory(.playback, mode: .voicePrompt,
        options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
      // Avoid speech over a call or while Siri is using the microphone.
      guard audio.promptStyle == .normal else {
        result("busy")
        return
      }
      try audio.setActive(true)
    } catch {
      // Audio can be temporarily unavailable even with a working voice.
      result("busy")
      return
    }
    if speech == nil {
      speech = AVSpeechSynthesizer()
      speech?.delegate = self
    }
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = voice
    current = utterance
    reply = result
    scheduleTimeout(seconds: 20)
    speech?.speak(utterance)
  }

  private func scheduleTimeout(seconds: Int) {
    deadline?.cancel()
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      if self.interrupted {
        self.finish("busy")
      } else {
        self.finish(false)
        self.speech = nil
      }
    }
    deadline = item
    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds), execute: item)
  }

  func stop() { finish(true) }

  private func finish(_ outcome: Any, completed: Bool = false) {
    deadline?.cancel()
    deadline = nil
    let result = reply
    reply = nil
    interrupted = false
    if current != nil {
      current = nil
      if !completed { speech?.stopSpeaking(at: .immediate) }
      try? audio.setActive(false, options: .notifyOthersOnDeactivation)
    }
    result?(outcome)
  }

  func beginInterruption() {
    guard !interrupted else { return }
    interrupted = true
    // The system has already deactivated the audio session.
    current = nil
    speech?.stopSpeaking(at: .immediate)
    scheduleTimeout(seconds: 30)
  }

  func endInterruption(resume: Bool) {
    guard interrupted else { return }
    if resume { finish("refresh") } else { stop() }
  }

  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance
  ) {
    Task { @MainActor in
      if self.current === utterance { self.finish(true, completed: true) }
    }
  }

  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance
  ) {
    Task { @MainActor in
      if self.current === utterance { self.finish("busy", completed: true) }
    }
  }
}
