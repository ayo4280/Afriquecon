param(
  [string]$ProjectRef = "hniimfwovqqjfdwoixae",
  [string]$Only = ""
)

$ErrorActionPreference = "Stop"

Write-Host "Paste a Supabase access token beginning with sbp_. The token will not be displayed."
$secureToken = Read-Host "Supabase access token" -AsSecureString
$pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureToken)

try {
  $env:SUPABASE_ACCESS_TOKEN = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
}
finally {
  [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
}

try {
  if ($env:SUPABASE_ACCESS_TOKEN -notmatch '^sbp_[A-Za-z0-9_-]{20,}$') {
    throw "Invalid token format. Paste only the complete Supabase access token beginning with sbp_."
  }

  $projectRoot = Split-Path -Parent $PSScriptRoot
  Push-Location $projectRoot
  try {
    $functions = @(
      "admin-create-user",
      "create-passenger-reservation",
      "create-payment-intent",
      "generate-ai-text",
      "notify-large-cargo-approval",
      "payment-webhook",
      "verify-ticket",
      "telegram-webhook"
    )

    if ($Only) {
      if ($functions -notcontains $Only) { throw "Unknown function: $Only" }
      $functions = @($Only)
    }

    foreach ($function in $functions) {
      Write-Host "Deploying $function..." -ForegroundColor Cyan
      npx.cmd --yes supabase@latest functions deploy $function --no-verify-jwt --project-ref $ProjectRef
      if ($LASTEXITCODE -ne 0) {
        throw "Deployment failed for $function."
      }
    }

    Write-Host "Deployed successfully: $($functions -join ', ')" -ForegroundColor Green
  }
  finally {
    Pop-Location
  }
}
finally {
  Remove-Item Env:SUPABASE_ACCESS_TOKEN -ErrorAction SilentlyContinue
}
