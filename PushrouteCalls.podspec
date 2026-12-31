# Incoming calls, for an app that has them. Apart from the pod Pushroute, so that no other app takes PushKit and CallKit.
Pod::Spec.new do |s|
  s.name = 'PushrouteCalls'
  # The same as the one of Pushroute.podspec: a test looks at it.
  s.version = '0.6.0'
  s.summary = 'Incoming calls of the Pushroute push platform, with PushKit and CallKit.'
  s.description = <<~TEXT
    The app's backend makes the phone ring with the call screen of iOS, also with the app closed. Shows every call that
    arrives, as Apple asks, and takes it off when it is over.
  TEXT
  s.homepage = 'https://github.com/PushRoute/pushroute-ios'
  s.license = { :type => 'Apache-2.0', :file => 'LICENSE' }
  s.author = 'Pushroute'
  s.source = { :git => 'https://github.com/PushRoute/pushroute-ios.git', :tag => s.version.to_s }

  s.ios.deployment_target = '15.0'
  s.swift_versions = ['5.9', '6.0']

  s.source_files = 'Sources/PushrouteCalls/**/*.swift'
  s.frameworks = 'Foundation', 'PushKit', 'CallKit', 'AVFAudio', 'CryptoKit'
  s.dependency 'Pushroute', s.version.to_s
end
