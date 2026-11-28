通过多个 GitHub 镜像站点自动尝试 git 操作，按历史成功率智能排序，实现中国大陆无障碍访问 GitHub 仓库。

# 安装

```powershell
Install-Module -Name GitHub加速 -Scope AllUsers
```

# 命令

| 命令 | 用途 |
|------|------|
| `拉取-GitHub镜像` | 在现有仓库中通过镜像站拉取与本地当前分支同名的远端分支（或 `-分支` 指定的分支）并自动切换到该分支 |
| `克隆-GitHub镜像` | 通过镜像站浅克隆仓库（只取一个分支的最新提交，可用 `-分支` 指定） |
| `推送-GitHub` | 推送当前分支，支持可选代理（首次指定即永久记住） |
| `恢复-GitHub文件` | 将指定提交中的普通文件或 Git LFS 文件恢复到指定路径 |
| `查看-镜像统计` | 查看各镜像站的历史成功率、耗时等统计 |
| `重置-镜像统计` | 清除统计记录，从头开始 |

# 用法

## 拉取

在任意 Git 仓库中执行：

```powershell
# 拉取与本地当前分支同名的远端分支（默认镜像站）
拉取-GitHub镜像

# 拉取指定分支并自动切换
拉取-GitHub镜像 -分支 "release-7.5"

# 指定自定义镜像站
拉取-GitHub镜像 -镜像站前缀 "https://gh-proxy.cn/", "https://gh-proxy.org/"

# 从 upstream 拉取
拉取-GitHub镜像 -远程名 "upstream"
```

若本地文件改动阻止快进合并，命令会列出实际冲突的文件并询问是否覆盖；确认后仅放弃这些文件的本地改动并重试快进，其它文件和本地提交不受影响。直接回车或选择 `n` 会保留全部改动并中止。若本地与远程历史已经分叉，则会单独询问是否用远程版本覆盖整个本地分支；其它无法明确归因为文件覆盖的失败不会触发强制覆盖。

## 克隆

```powershell
# 克隆仓库到本地
克隆-GitHub镜像 "https://github.com/PowerShell/PowerShell.git" "D:\PowerShell"

# 支持 SSH 地址
克隆-GitHub镜像 "git@github.com:用户/仓库.git" "D:\Repo"

# 指定自定义镜像站
克隆-GitHub镜像 "https://github.com/torvalds/linux.git" "D:\linux" -镜像站前缀 "https://gh-proxy.cn/"

# 指定分支（不指定则克隆远端默认分支）
克隆-GitHub镜像 "https://github.com/PowerShell/PowerShell.git" -分支 "release-7.5"
```

克隆完成后，本地分支自动关联（跟踪）`origin` 同名分支，`git status` 直接显示与远程的差异，`git pull`/`git push` 无需额外配置；且远程 `origin` 直接指向原始 GitHub 地址（而非镜像站），因此之后的 `git pull`、`git push`、以及 `拉取-GitHub镜像` 等操作都直接面向 GitHub，不受克隆时所用镜像的影响。

克隆支持**断点续传**：内部采用 `git init` + `git fetch` 实现，已下载的对象会保留在本地。若某次所有镜像都失败（如大仓库传到一半断流），再次运行同一条克隆命令即可从断点继续，只补拉缺失部分，还可以换用其他镜像站续传。

## 恢复历史文件

```powershell
恢复-GitHub文件 -仓库目录 "C:\Users\vhtmf\Documents\MATLAB\Transfer-learning" -提交 "ab6381f3b26d3f28b8fbbd470aa14ee147c3f09a" -文件路径 "英文论文/图3.svg" -目标路径 "英文论文\旧图3.svg"
```

该命令直接读取本地仓库中指定提交的文件对象，不切换分支、不修改暂存区，也不改动工作区中的其它文件。普通文件按原始字节恢复；Git LFS 指针文件会还原为真实内容并校验 SHA-256 和大小，LFS 内容未缓存时按仓库现有配置自动下载。

目标相对路径以仓库根目录为基准，父目录不存在时自动创建；目标文件已存在时会被替换，恢复或校验失败不会替换原文件。指定提交及其文件对象必须已存在于本地仓库。

## 推送（支持可选代理）

拉取走镜像，推送需要直连 GitHub。`推送-GitHub` 支持通过本地代理推送。代理只需在第一次推送时通过 `-代理` 参数指定一次，之后永久记住，以后直接推送即可：

```powershell
# 首次推送：指定代理，自动保存，之后无需再指定
推送-GitHub -代理 "http://127.0.0.1:7890"

# 以后推送：自动使用记住的代理
推送-GitHub

# 指定仓库目录（第一个位置参数，默认当前目录，可不写参数名）
推送-GitHub "D:\Repo"

# 显式指定远程（不指定时自动选择：有 origin 用 origin；
# 无 origin 且仅一个远程则用该远程；无 origin 且多个远程则报错）
推送-GitHub -远程名 "upstream"

# 清除记住的代理，恢复直连
推送-GitHub -代理 ""
```

代理只影响本模块的推送功能：代理仅以 `git -c http.proxy=... -c https.proxy=...` 命令行参数形式在本次进程内生效，不写入任何 git 配置、不修改全局环境变量，用户手动执行的 `git push` 等命令完全不受影响。代理保存在 `%TEMP%\镜像拉取记录.json` 中。

若当前分支尚未设置跟踪（上游），推送时会自动建立跟踪关系（相当于 `git push -u`），之后即可直接用 `git pull` / `git push`。

若推送被远端以 non-fast-forward 拒绝（远端存在本地没有的提交），命令会交互式询问是否强推覆盖远端：确认则使用 `git push --force-with-lease` 强推（远端独有的提交将丢失，请谨慎）；否则放弃推送，需先拉取合并远端更改。

若仓库启用了 **Git LFS**（常见于上游为大仓库的 fork，如 vscode），推送时 git-lfs 默认要上传推送范围内所有被引用的 LFS 对象；而 fork 不共享上游的 LFS 存储，第一次推送往往要白传几百 MB 的上游 LFS 数据。`推送-GitHub` 会自动检测本次推送范围的提交是否真正改动了 LFS 文件：**没改就自动跳过 LFS 上传**（仅推送 git 对象与 LFS 指针，等同 `GIT_LFS_SKIP_PUSH=1`，上游 LFS 内容不受影响）；确实改了 LFS 文件才正常上传。

## 统计管理

```powershell
# 查看各镜像站历史表现
查看-镜像统计

# 重置统计
重置-镜像统计
```

# 工作原理

1. 获取仓库 HTTPS 地址（SSH 地址自动转换）
2. 读取本地镜像成功/失败记录，按拉普拉斯平滑后的成功率排序（评分 = (成功+1)/(总次数+2)；记录按镜像站维度统计，跨仓库共享；无记录的镜像得 50%，有记录的向 50% 收敛，样本越少收敛越强）
3. 按评分从高到低依次尝试各镜像站
4. 成功后记录统计并继续操作（fetch 后自动切换到拉取的分支，本地无此分支时自动创建，再 `git merge --ff-only` 快进）

# 默认镜像站

| 镜像站 | URL |
|--------|-----|
| gh-proxy.cn | `https://gh-proxy.cn/` |
| gh-proxy.org | `https://gh-proxy.org/` |
| ghproxy.net | `https://ghproxy.net/` |
| gh-proxy.com | `https://gh-proxy.com/` |
| gh.llkk.cc | `https://gh.llkk.cc/` |
| ghfast.top | `https://ghfast.top/` |
| gh-proxy.net | `https://gh-proxy.net/` |
| hub.gitmirror.com | `https://hub.gitmirror.com/` |

由于不同网络环境下各镜像站的可用性会有差异，模块内置了多个镜像站；实际执行时按各镜像的历史成功率智能排序，在当前环境下能用的镜像会自动排到最前面。
