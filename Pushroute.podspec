# For apps and bridges (React Native, Flutter) that take their iOS dependencies from CocoaPods. The same
# sources as the Swift package. Until the pod is published, point at the repository:
#   pod 'Pushroute', :git => 'https://github.com/PushRoute/pushroute-ios.git', :branch => 'main'
Pod::Spec.new do |s|
  s.name = 'Pushroute'
  # Written by scripts/release.py. On main it is the last minor, and each release has its own.
  s.version = '0.8.0'
  s.summary = 'iOS SDK of the Pushroute push platform: notifications, in-app messages and Live Activities.'
  s.description = <<~TEXT
    Registers the device, keeps its tags, groups and login in step with the platform, reports arrivals,
    openings and outcomes, shows pictures, videos, sounds, buttons and replies, draws messages inside the
    app and follows Live Activities. No dependencies, no method swizzling.
  TEXT
  s.homepage = 'https://github.com/PushRoute/pushroute-ios'
  s.license = { :type => 'Apache-2.0', :file => 'LICENSE' }
  s.author = 'Pushroute'
  s.source = { :git => 'https://github.com/PushRoute/pushroute-ios.git', :tag => s.version.to_s }

  s.ios.deployment_target = '15.0'
  s.swift_versions = ['5.9', '6.0']

  s.source_files = 'Sources/Pushroute/**/*.swift'
  # The privacy manifest, in a bundle of its own as Apple asks of an SDK.
  s.resource_bundles = { 'Pushroute_Privacy' => ['Sources/Pushroute/PrivacyInfo.xcprivacy'] }
  s.frameworks = 'Foundation', 'UserNotifications', 'UIKit', 'Network', 'Security', 'CryptoKit', 'UniformTypeIdentifiers', 'ImageIO', 'Intents', 'UserNotificationsUI', 'StoreKit'
  s.weak_frameworks = 'ActivityKit', 'WidgetKit'
end
