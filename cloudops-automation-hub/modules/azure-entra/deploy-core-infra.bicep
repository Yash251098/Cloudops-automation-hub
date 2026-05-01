// =============================================================
// CloudOps Automation Hub - Azure Resource Group + Core Infra
// Module: azure-entra
// =============================================================

@description('Environment name (dev, staging, prod)')
@allowed(['dev', 'staging', 'prod'])
param environment string = 'dev'

@description('Azure region for all resources')
param location string = resourceGroup().location

@description('Project name prefix for resource naming')
param projectName string = 'cloudops'

@description('Tags to apply to all resources')
param tags object = {
  Project: 'CloudOps Automation Hub'
  Environment: environment
  ManagedBy: 'Bicep-IaC'
  Owner: 'InfraTeam'
}

// ─── Variables ───────────────────────────────────────────────
var nameSuffix = '${projectName}-${environment}'
var storageAccountName = toLower(replace('sa${nameSuffix}', '-', ''))
var keyVaultName = 'kv-${nameSuffix}'
var logAnalyticsName = 'law-${nameSuffix}'
var automationAccountName = 'aa-${nameSuffix}'

// ─── Log Analytics Workspace ─────────────────────────────────
resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2022-10-01' = {
  name: logAnalyticsName
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 90
    features: {
      enableLogAccessUsingOnlyResourcePermissions: true
    }
  }
}

// ─── Storage Account (for automation state & logs) ───────────
resource storageAccount 'Microsoft.Storage/storageAccounts@2023-01-01' = {
  name: storageAccountName
  location: location
  tags: tags
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
    supportsHttpsTrafficOnly: true
    encryption: {
      services: {
        blob: { enabled: true }
        file: { enabled: true }
      }
      keySource: 'Microsoft.Storage'
    }
  }
}

// ─── Key Vault (secrets for automation) ──────────────────────
resource keyVault 'Microsoft.KeyVault/vaults@2023-02-01' = {
  name: keyVaultName
  location: location
  tags: tags
  properties: {
    sku: {
      family: 'A'
      name: 'standard'
    }
    tenantId: subscription().tenantId
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 90
    enablePurgeProtection: true
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'AzureServices'
    }
  }
}

// ─── Azure Automation Account ─────────────────────────────────
resource automationAccount 'Microsoft.Automation/automationAccounts@2023-11-01' = {
  name: automationAccountName
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'Basic'
    }
    encryption: {
      keySource: 'Microsoft.Automation'
    }
  }
}

// ─── Link Automation Account to Log Analytics ─────────────────
resource automationDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-${automationAccountName}'
  scope: automationAccount
  properties: {
    workspaceId: logAnalytics.id
    logs: [
      { category: 'JobLogs'; enabled: true }
      { category: 'JobStreams'; enabled: true }
      { category: 'AuditEvent'; enabled: true }
    ]
    metrics: [
      { category: 'AllMetrics'; enabled: true }
    ]
  }
}

// ─── Outputs ─────────────────────────────────────────────────
output keyVaultName string = keyVault.name
output keyVaultUri string = keyVault.properties.vaultUri
output storageAccountName string = storageAccount.name
output logAnalyticsWorkspaceId string = logAnalytics.id
output automationAccountName string = automationAccount.name
