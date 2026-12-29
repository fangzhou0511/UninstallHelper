#!/bin/zsh
set -eu
cd "$(dirname "$0")"
mkdir -p .build
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
swiftc -warnings-as-errors -typecheck Sources/*.swift
swiftc -warnings-as-errors Sources/{AppTarget,Catalog,Traces,CleanupDiagnosis}.swift Tests/RegistrationTests.swift -o .build/registration-tests
.build/registration-tests
swiftc -warnings-as-errors Sources/NavigationGestures.swift Tests/NavigationGestureTests.swift -o .build/navigation-gesture-tests
.build/navigation-gesture-tests
swiftc -warnings-as-errors Sources/{FolderScan,FileActivity}.swift Tests/FileActivityTests.swift -o .build/file-activity-tests
.build/file-activity-tests
swiftc -warnings-as-errors Sources/AppFootprint.swift Tests/AppFootprintTests.swift -o .build/footprint-tests
.build/footprint-tests
swiftc -warnings-as-errors Sources/{AppTarget,AppActivity}.swift Tests/AppActivityTests.swift -o .build/app-activity-tests
.build/app-activity-tests
swiftc -warnings-as-errors Sources/{AppTarget,AppActivity,AppUsage,AppFootprint}.swift Tests/AppUsageTests.swift -o .build/usage-tests
.build/usage-tests
swiftc -warnings-as-errors Sources/CleanupDiagnosis.swift Tests/CleanupDiagnosisTests.swift -o .build/cleanup-diagnosis-tests
.build/cleanup-diagnosis-tests
swiftc -warnings-as-errors Sources/{AppTarget,AppFootprint,StorageScan}.swift Tests/StorageScanTests.swift -o .build/storage-tests
.build/storage-tests
swiftc -warnings-as-errors Sources/{AppTarget,AppFootprint,StorageScan,StorageLedger}.swift Tests/StorageLedgerTests.swift -o .build/ledger-tests
.build/ledger-tests
swiftc -warnings-as-errors Sources/{AppTarget,AppFootprint,StorageScan,RemnantGroups}.swift Tests/RemnantGroupTests.swift -o .build/remnant-group-tests
.build/remnant-group-tests
swiftc -warnings-as-errors Sources/{AppTarget,AppFootprint,Catalog,Traces,SlimService,CleanupDiagnosis}.swift Tests/SlimTests.swift -o .build/slim-tests
.build/slim-tests
swiftc -warnings-as-errors Sources/{AppTarget,Catalog,Traces,CleanupDiagnosis,Vault,BatchUninstall}.swift Tests/BatchUninstallTests.swift -o .build/batch-tests
.build/batch-tests
swiftc -warnings-as-errors Sources/{AppTarget,AppFootprint,StorageScan,Catalog,Traces,CleanupDiagnosis,Vault,RemnantBatch}.swift Tests/RemnantBatchTests.swift -o .build/residual-tests
.build/residual-tests
swiftc -warnings-as-errors Sources/{AppTarget,AppFootprint,StorageScan,Catalog,Traces,CleanupDiagnosis,RemnantRisk}.swift Tests/RemnantRiskTests.swift -o .build/remnant-risk-tests
.build/remnant-risk-tests
swiftc -warnings-as-errors Sources/{AppTarget,Catalog,Traces,CleanupDiagnosis,Vault,RemnantIcons}.swift Tests/RemnantIconTests.swift -o .build/remnant-icon-tests
.build/remnant-icon-tests
swiftc -warnings-as-errors Sources/{AppTarget,AppFootprint,StorageScan,Catalog,Traces,CleanupDiagnosis,RemnantRisk,Vault,RemnantIcons,RemnantGroups,RemnantNames}.swift Tests/RemnantNameTests.swift -o .build/remnant-name-tests
.build/remnant-name-tests
swiftc -warnings-as-errors Sources/AppTarget.swift Tests/AppTargetTests.swift -o .build/app-target-tests
.build/app-target-tests
swiftc -warnings-as-errors Sources/{AppTarget,Catalog,Traces,CleanupDiagnosis}.swift Tests/UniversalTests.swift -o .build/universal-tests
.build/universal-tests
swiftc -warnings-as-errors Sources/{AppTarget,Catalog,Traces,CleanupDiagnosis,Vault}.swift Tests/AppVaultTests.swift -o .build/app-vault-tests
.build/app-vault-tests
swiftc -warnings-as-errors -D VAULT_TESTS Sources/AppTarget.swift Sources/Catalog.swift Sources/CleanupDiagnosis.swift Sources/Vault.swift Tests/VaultTests.swift -o .build/vault-tests
.build/vault-tests
swiftc -warnings-as-errors -D TRACE_TESTS Sources/Traces.swift Tests/TraceTests.swift -o .build/trace-tests
.build/trace-tests
swiftc -warnings-as-errors Sources/FolderScan.swift Tests/FolderScanTests.swift -o .build/scan-tests
.build/scan-tests
swiftc -warnings-as-errors Sources/FolderScan.swift Sources/FolderAdvice.swift Tests/FolderAdviceTests.swift -o .build/advice-tests
.build/advice-tests
swiftc -warnings-as-errors Sources/FolderScan.swift Sources/FolderTrash.swift Tests/FolderTrashTests.swift -o .build/folder-trash-tests
.build/folder-trash-tests
swiftc -warnings-as-errors Sources/{AppTarget,Catalog,Traces,CleanupDiagnosis,FolderScan,FolderAdvice,FolderBrowser,FolderTrash}.swift Tests/FolderBrowserTests.swift -o .build/browser-tests
.build/browser-tests
