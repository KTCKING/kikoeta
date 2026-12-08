Pod::Spec.new do |s|
  s.name             = 'kikoeta_ios_files'
  s.version          = '0.1.0'
  s.summary          = 'iOS folder picking with security-scoped access for Kikoeta'
  s.description      = <<-DESC
Presents UIDocumentPickerViewController for folder selection and keeps the
security-scoped resource open so Flutter can read the user's lyrics folder.
                       DESC
  s.homepage         = 'https://github.com/chenflxs/kikoeta'
  s.license          = { :type => 'MIT' }
  s.author           = { 'Kikoeta' => 'noreply@example.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform         = :ios, '13.0'
  s.swift_version    = '5.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
