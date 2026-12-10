@{
    # Static proxy catalog only: the bundled analyzer has no 19045/20348 profile.
    # Actual Windows 10 / Server 2022 Desktop 5.1 integration remains mandatory.
    IncludeRules = @('PSUseCompatibleSyntax', 'PSUseCompatibleCommands')
    Rules = @{
        PSUseCompatibleSyntax = @{ Enable = $true; TargetVersions = @('5.1') }
        PSUseCompatibleCommands = @{
            Enable = $true
            TargetProfiles = @('win-8_x64_10.0.17763.0_5.1.17763.316_x64_4.0.30319.42000_framework')
        }
    }
}
