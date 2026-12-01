# Git 命令执行相关的内部辅助函数

function 组成-Git参数 {
	param(
		[Parameter(Mandatory = $true)]
		[string[]]$参数,

		[Parameter()]
		[AllowEmptyString()]
		[string]$代理 = ""
	)

	# 代理仅通过 -c 命令行参数注入本次进程（不写入任何 git 配置文件），
	# 因此不影响用户手动执行 git。
	$完整参数 = @()
	if (-not [string]::IsNullOrWhiteSpace($代理)) {
		$完整参数 += @("-c", "http.proxy=$代理", "-c", "https.proxy=$代理")
	}
	$完整参数 += $参数
	return $完整参数
}

function 执行-Git命令 {
	param(
		[Parameter(Mandatory = $true)]
		[string[]]$参数,

		[Parameter()]
		[AllowEmptyString()]
		[string]$代理 = ""
	)

	& git @(组成-Git参数 $参数 $代理)
	if ($LASTEXITCODE -ne 0) {
		throw "git $($参数 -join ' ') 执行失败。"
	}
}

function 尝试-Git命令 {
	param(
		[Parameter(Mandatory = $true)]
		[string[]]$参数,

		[Parameter()]
		[AllowEmptyString()]
		[string]$代理 = ""
	)

	# 原生命令的标准输出若直接进入成功输出流，会与布尔返回值一起组成数组，导致调用方把失败误判为成功。
	& git @(组成-Git参数 $参数 $代理) | Out-Host
	return ($LASTEXITCODE -eq 0)
}

<#
.SYNOPSIS
	以 UTF-8 原始字节读取 Git 的 NUL 分隔路径输出。
.DESCRIPTION
	自动为参数添加 -z，绕过 core.quotePath 对中文等路径的八进制转义，并正确保留路径中的空格、引号和换行。标准输出与错误输出并发读取，避免管道缓冲区填满造成等待。Git 命令失败或路径不是有效 UTF-8 时抛错，调用方中止而不会执行覆盖。
#>
function 读取-Git路径列表 {
	param(
		[Parameter(Mandatory = $true)]
		[string[]]$参数,

		[Parameter()]
		[AllowEmptyString()]
		[string]$代理 = ""
	)

	$进程 = $null
	$输出缓冲区 = $null
	$错误缓冲区 = $null
	try {
		# -z 必须位于子命令之后、可能存在的 -- 之前；追加到末尾会被 diff 当作路径参数。
		$路径参数 = @($参数[0], "-z") + @($参数 | Select-Object -Skip 1)
		$完整参数 = 组成-Git参数 $路径参数 $代理
		# Windows PowerShell 5.1 的 ProcessStartInfo 没有 ArgumentList；按 Windows 原生命令行规则逐个引用参数，中文路径不经过控制台文本编码转换。
		$参数字符串 = @($完整参数 | ForEach-Object {
			if (-not [string]::IsNullOrEmpty($_) -and $_ -notmatch '[\s"]') {
				$_
			}
			else {
				$已引用 = [regex]::Replace($_, '(\\*)"', '$1$1\"')
				$已引用 = [regex]::Replace($已引用, '(\\+)$', '$1$1')
				'"' + $已引用 + '"'
			}
		}) -join ' '
		$启动信息 = [System.Diagnostics.ProcessStartInfo]::new()
		$启动信息.FileName = (Get-Command git -CommandType Application).Source
		$启动信息.Arguments = $参数字符串
		$启动信息.UseShellExecute = $false
		$启动信息.RedirectStandardOutput = $true
		$启动信息.RedirectStandardError = $true
		$启动信息.CreateNoWindow = $true
		# .NET 子进程不会自动跟随 PowerShell 的 Push-Location，必须显式传入当前文件系统目录，否则会在模块工作区而非目标仓库中运行。
		$启动信息.WorkingDirectory = (Get-Location).ProviderPath
		$进程 = [System.Diagnostics.Process]::new()
		$进程.StartInfo = $启动信息
		if (-not $进程.Start()) {
			throw "无法启动 git 以读取路径。"
		}
		$输出缓冲区 = [System.IO.MemoryStream]::new()
		$错误缓冲区 = [System.IO.MemoryStream]::new()
		$输出任务 = $进程.StandardOutput.BaseStream.CopyToAsync($输出缓冲区)
		$错误任务 = $进程.StandardError.BaseStream.CopyToAsync($错误缓冲区)
		$进程.WaitForExit()
		[System.Threading.Tasks.Task]::WaitAll(@($输出任务, $错误任务))
		if ($进程.ExitCode -ne 0) {
			$错误文本 = [System.Text.Encoding]::UTF8.GetString($错误缓冲区.ToArray()).Trim()
			throw "git 读取路径失败：$错误文本"
		}

		$字节 = $输出缓冲区.ToArray()
		$UTF8 = [System.Text.UTF8Encoding]::new($false, $true)
		$路径列表 = [System.Collections.Generic.List[string]]::new()
		$起点 = 0
		for ($索引 = 0; $索引 -lt $字节.Length; $索引++) {
			if ($字节[$索引] -ne 0) {
				continue
			}
			$路径列表.Add($UTF8.GetString($字节, $起点, $索引 - $起点))
			$起点 = $索引 + 1
		}
		if ($起点 -ne $字节.Length) {
			throw "git 的 NUL 分隔路径输出不完整。"
		}
		return @($路径列表)
	}
	finally {
		if ($null -ne $进程) {
			$进程.Dispose()
		}
		if ($null -ne $输出缓冲区) {
			$输出缓冲区.Dispose()
		}
		if ($null -ne $错误缓冲区) {
			$错误缓冲区.Dispose()
		}
	}
}

<#
.SYNOPSIS
	找出同时存在本地改动和目标提交变更、因而可能阻止快进合并的文件。
.DESCRIPTION
	不依赖 git 错误文本的语言或格式，而是分别比较本地改动、未跟踪文件与 HEAD 到目标提交的文件差异，取交集返回。路径使用原始 UTF-8 字节和 NUL 分隔，避免中文被转义成不存在的文件名。检测失败时抛错，调用方保守中止，不执行覆盖。
#>
function 获取-阻止快进文件 {
	param(
		[Parameter(Mandatory = $true)]
		[string]$目标提交
	)

	$远端更改 = @(读取-Git路径列表 @("diff", "--name-only", "HEAD", $目标提交, "--"))
	$本地更改 = @(读取-Git路径列表 @("diff", "--name-only", "HEAD", "--"))
	$未跟踪 = @(读取-Git路径列表 @("ls-files", "--others", "--exclude-standard"))
	$本地候选 = @($本地更改) + @($未跟踪)
	return @($本地候选 | Where-Object { $远端更改 -contains $_ } | Select-Object -Unique)
}

<#
.SYNOPSIS
	放弃指定文件的本地改动，为重试快进合并做准备。
.DESCRIPTION
	HEAD 中已有的文件同时恢复到 HEAD 的暂存区和工作区版本；仅存在于暂存区的新增文件从暂存区和工作区删除；未跟踪文件通过 git clean 定点删除。所有路径均使用字面 pathspec，避免通配符扩大影响范围。
#>
function 放弃-本地文件修改 {
	param(
		[Parameter(Mandatory = $true)]
		[string[]]$文件列表
	)

	foreach ($文件 in $文件列表) {
		$HEAD对象类型 = 尝试读取-Git文本 @("cat-file", "-t", "HEAD:$文件")
		if (-not [string]::IsNullOrWhiteSpace($HEAD对象类型)) {
			执行-Git命令 @("checkout", "HEAD", "--", ":(literal)$文件")
		}
		else {
			$已跟踪 = 尝试读取-Git文本 @("ls-files", "--", ":(literal)$文件")
			if (-not [string]::IsNullOrWhiteSpace($已跟踪)) {
				执行-Git命令 @("rm", "-f", "--", ":(literal)$文件")
			}
			else {
				执行-Git命令 @("clean", "-f", "--", ":(literal)$文件")
			}
		}
	}
}

<#
.SYNOPSIS
	执行 git 命令，输出实时显示到控制台并同时收集，用于区分「用户取消」与普通失败。
.DESCRIPTION
	返回对象包含 成功（退出码是否为 0）和 用户取消（输出中是否出现用户取消身份验证对话框的特征文本）。调用方在 用户取消 为真时应中止流程且不记录镜像成败。注意：输出经管道收集后 git 不再显示 \r 进度刷新（stderr 非终端时 git 自动省略进度），但 "fatal:" 等以换行结束的错误信息会逐行实时显示。
#>
function Git执行并区分取消 {
	param(
		[Parameter(Mandatory = $true)]
		[string[]]$参数,

		[Parameter()]
		[AllowEmptyString()]
		[string]$代理 = ""
	)

	$输出行 = [System.Collections.Generic.List[string]]::new()
	$原错误策略 = $ErrorActionPreference
	$ErrorActionPreference = "Continue"
	& git @(组成-Git参数 $参数 $代理) 2>&1 | ForEach-Object {
		$行 = "$_"
		$输出行.Add($行)
		if (-not [string]::IsNullOrWhiteSpace($行)) {
			Write-Host $行
		}
	}
	$退出码 = $LASTEXITCODE
	$ErrorActionPreference = $原错误策略

	# GCM 取消对话框会输出 "fatal: User cancelled dialog."，随后 git 报"fatal: Authentication failed for ..."。只把「用户取消对话框」这一确切特征视为取消，单独的 Authentication failed 可能来自镜像限流，仍按镜像失败处理。
	$已取消 = $输出行 | Where-Object {
		$_ -match '(?i)user cancell'
	}

	# 「找不到远端引用」属于用户输入错误（分支名写错或该分支确实不存在），换任何镜像结果都一样，应立即中止，不继续尝试、不记镜像统计。
	$分支不存在 = $输出行 | Where-Object {
		$_ -match "(?i)couldn't find remote ref" -or
		$_ -match '(?i)remote ref .* does not exist' -or
		$_ -match '(?i)no such ref was fetched'
	}

	return [pscustomobject]@{
		成功     = ($退出码 -eq 0)
		用户取消   = [bool]$已取消
		分支不存在 = [bool]$分支不存在
	}
}

function 读取-Git文本 {
	param(
		[Parameter(Mandatory = $true)]
		[string[]]$参数,

		[Parameter()]
		[AllowEmptyString()]
		[string]$代理 = ""
	)

	$输出 = & git @(组成-Git参数 $参数 $代理)
	if ($LASTEXITCODE -ne 0) {
		throw "git $($参数 -join ' ') 执行失败。"
	}

	return ($输出 -join "`n").Trim()
}

<#
.SYNOPSIS
	执行只读的 git 命令并返回输出，失败时返回空字符串而非抛错。
	合并 stderr 并用 try/catch 兜底，确保在 EAP=Stop 下绝不影响调用者。
#>
function 尝试读取-Git文本 {
	param(
		[Parameter(Mandatory = $true)]
		[string[]]$参数,

		[Parameter()]
		[AllowEmptyString()]
		[string]$代理 = ""
	)

	try {
		$输出 = & git @(组成-Git参数 $参数 $代理) 2>&1
		if ($LASTEXITCODE -ne 0) {
			return ""
		}

		return (($输出 | ForEach-Object { "$_" }) -join "`n").Trim()
	}
	catch {
		return ""
	}
}
