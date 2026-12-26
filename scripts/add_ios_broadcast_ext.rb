#!/usr/bin/env ruby
# frozen_string_literal: true

# Adds the Zero-App-Group `AstraBroadcastExtension` ReplayKit Broadcast Upload Extension
# target to `app/ios/Runner.xcodeproj` and embeds it into `Runner.app/PlugIns/`.
#
# Run on macOS CI (GitHub Actions `macos-15`) after `gem install xcodeproj`.

require 'xcodeproj'

project_path = ARGV[0] || File.expand_path('../app/ios/Runner.xcodeproj', __dir__)
ext_name = 'AstraBroadcastExtension'
ext_bundle_id = 'com.astracast.astracast.AstraBroadcastExtension'

project = Xcodeproj::Project.open(project_path)

if project.targets.any? { |t| t.name == ext_name }
  puts "[add_ios_broadcast_ext] Target #{ext_name} already exists, skipping."
  exit 0
end

runner_target = project.targets.find { |t| t.name == 'Runner' }
raise 'Runner target not found in Runner.xcodeproj' unless runner_target

# Create iOS App Extension target
ext_target = project.new_target(:app_extension, ext_name, :ios, '15.0')

# Ensure build configurations match project (Debug, Release, Profile)
project.build_configurations.each do |proj_cfg|
  next if ext_target.build_configurations.any? { |c| c.name == proj_cfg.name }

  cfg = project.new(Xcodeproj::Project::Object::XCBuildConfiguration)
  cfg.name = proj_cfg.name
  release_cfg = ext_target.build_configurations.find { |c| c.name == 'Release' }
  cfg.build_settings = release_cfg ? Marshal.load(Marshal.dump(release_cfg.build_settings)) : {}
  ext_target.build_configuration_list.build_configurations << cfg
end

# Add AstraBroadcastExtension group & source files
ext_group = project.main_group.children.find { |g| g.display_name == ext_name } ||
            project.main_group.new_group(ext_name, ext_name)

sample_ref = ext_group.files.find { |f| f.path == 'SampleHandler.swift' } ||
             ext_group.new_reference('SampleHandler.swift')
plist_ref = ext_group.files.find { |f| f.path == 'Info.plist' } ||
            ext_group.new_reference('Info.plist')
_ = plist_ref

ext_target.add_file_references([sample_ref])

# Link Apple hardware capture, encoding & local duel alert frameworks
%w[ReplayKit VideoToolbox AudioToolbox CoreMedia CoreVideo ImageIO UserNotifications].each do |fw|
  ext_target.add_system_framework(fw)
end

# Configure build settings for ALL configurations (ZERO App Group entitlements!)
ext_target.build_configurations.each do |cfg|
  s = cfg.build_settings
  s['INFOPLIST_FILE'] = "#{ext_name}/Info.plist"
  s['PRODUCT_BUNDLE_IDENTIFIER'] = ext_bundle_id
  s['PRODUCT_NAME'] = '$(TARGET_NAME)'
  s['SWIFT_VERSION'] = '5.0'
  s['IPHONEOS_DEPLOYMENT_TARGET'] = '15.0'
  s['TARGETED_DEVICE_FAMILY'] = '1,2'
  s['SDKROOT'] = 'iphoneos'
  s['SUPPORTED_PLATFORMS'] = 'iphoneos'
  s['SKIP_INSTALL'] = 'YES'
  s['APPLICATION_EXTENSION_API_ONLY'] = 'YES'
  s['ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES'] = 'NO'
  s['CLANG_ENABLE_MODULES'] = 'YES'
  s['ENABLE_BITCODE'] = 'NO'
  s['GENERATE_INFOPLIST_FILE'] = 'NO'
  s['MARKETING_VERSION'] = '1.0.0'
  s['CURRENT_PROJECT_VERSION'] = '1'
  s['LD_RUNPATH_SEARCH_PATHS'] = [
    '$(inherited)',
    '@executable_path/Frameworks',
    '@executable_path/../../Frameworks'
  ]
  if cfg.name == 'Debug'
    s['SWIFT_OPTIMIZATION_LEVEL'] = '-Onone'
  else
    s['SWIFT_OPTIMIZATION_LEVEL'] = '-O'
    s['SWIFT_COMPILATION_MODE'] = 'wholemodule'
  end
  # Explicitly ensure no App Group entitlements file is bound so Free Apple IDs sign cleanly
  s.delete('CODE_SIGN_ENTITLEMENTS')
end

# Make Runner depend on AstraBroadcastExtension and embed .appex into Runner.app/PlugIns/
runner_target.add_dependency(ext_target)

embed_phase = runner_target.copy_files_build_phases.find { |p| p.dst_subfolder_spec == '13' } ||
              runner_target.new_copy_files_build_phase('Embed Foundation Extensions')
embed_phase.dst_subfolder_spec = '13' # 13 = PlugIns
embed_phase.dst_path = ''

build_file = embed_phase.add_file_reference(ext_target.product_reference)
build_file.settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }

# CRITICAL for Xcode 15/16 + Flutter: place "Embed Foundation Extensions" BEFORE "Thin Binary"
# to avoid the infamous `Thin Binary -> ProcessInfoPlistFile -> Copy .appex` dependency cycle.
thin_idx = runner_target.build_phases.index { |p| p.respond_to?(:name) && p.name == 'Thin Binary' }
if thin_idx
  runner_target.build_phases.delete(embed_phase)
  runner_target.build_phases.insert(thin_idx, embed_phase)
end

project.save
puts "[add_ios_broadcast_ext] Successfully added and embedded #{ext_name}.appex (Zero App Group)."
