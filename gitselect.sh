#!/bin/bash

# 交互式 Git 项目选择工具（自包含）
# 依赖: fzf, gitserver.txt

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
GITSERVER_FILE=""

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

# ── 工具函数 ───────────────────────────────────────────────

error_exit() {
    echo -e "${RED}错误: $1${NC}" >&2
    exit 1
}

success_msg() { echo -e "${GREEN}✓ $1${NC}"; }
warning_msg() { echo -e "${YELLOW}⚠ $1${NC}"; }
info_msg()    { echo -e "${BLUE}ℹ $1${NC}"; }

get_absolute_path() {
    local path="$1"
    if command -v realpath >/dev/null 2>&1; then
        realpath "$path"
    elif [[ "$path" = /* ]]; then
        echo "$path"
    else
        echo "$(pwd)/$path"
    fi
}

# ── 操作系统检测 ───────────────────────────────────────────

detect_os() {
    local os=""
    case "$(uname -s)" in
        Darwin*)  os="macos" ;;
        Linux*)
            if [[ -f /etc/os-release ]]; then
                . /etc/os-release
                case "$ID" in
                    ubuntu|debian|linuxmint|pop) os="debian" ;;
                    centos|rhel|fedora|rocky|alma|amzn) os="redhat" ;;
                    alpine) os="alpine" ;;
                    arch|manjaro) os="arch" ;;
                    *) os="linux_unknown" ;;
                esac
            else
                os="linux_unknown"
            fi
            ;;
        MINGW*|MSYS*|CYGWIN*) os="windows" ;;
        *) os="unknown" ;;
    esac
    echo "$os"
}

# ── 依赖自动安装 ──────────────────────────────────────────

install_package() {
    local pkg="$1"
    local os="$2"

    info_msg "正在安装 $pkg ..."
    case "$os" in
        macos)
            if ! command -v brew &>/dev/null; then
                info_msg "Homebrew 未安装，先安装 Homebrew..."
                /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" \
                    || error_exit "Homebrew 安装失败"
            fi
            brew install "$pkg" || error_exit "$pkg 安装失败"
            ;;
        debian)
            sudo apt-get update -qq && sudo apt-get install -y "$pkg" || error_exit "$pkg 安装失败"
            ;;
        redhat)
            if command -v dnf &>/dev/null; then
                sudo dnf install -y "$pkg" || error_exit "$pkg 安装失败"
            else
                sudo yum install -y "$pkg" || error_exit "$pkg 安装失败"
            fi
            ;;
        alpine)
            sudo apk add "$pkg" || error_exit "$pkg 安装失败"
            ;;
        arch)
            sudo pacman -S --noconfirm "$pkg" || error_exit "$pkg 安装失败"
            ;;
        *)
            error_exit "无法自动安装 $pkg，请手动安装后重试"
            ;;
    esac
    success_msg "$pkg 安装完成"
}

# ── 初始化检查 ──────────────────────────────────────────────

check_dependencies() {
    local os
    os=$(detect_os)

    # 检查 git
    if ! command -v git &>/dev/null; then
        warning_msg "未检测到 git，正在安装..."
        install_package "git" "$os"
    fi

    # 检查 fzf
    if ! command -v fzf &>/dev/null; then
        warning_msg "未检测到 fzf，正在安装..."
        install_package "fzf" "$os"
    fi

    success_msg "依赖检查通过 (git: $(git --version | awk '{print $3}'), fzf: $(fzf --version | awk '{print $1}'))"
    echo ""

    for path in "$(pwd)/gitserver.txt" "$SCRIPT_DIR/gitserver.txt" "$HOME/gitserver.txt"; do
        if [[ -f "$path" ]]; then
            GITSERVER_FILE=$(get_absolute_path "$path")
            break
        fi
    done
    [[ -z "$GITSERVER_FILE" ]] && error_exit "未找到 gitserver.txt"
}

# ── 从 gitserver.txt 解析项目列表 ──────────────────────────

parse_projects() {
    while IFS= read -r line; do
        line=$(echo "$line" | xargs)
        [[ -z "$line" ]] && continue
        local path="${line#*://*/}"
        local group="${path%%/*}"
        local project="${path#*/}"
        project="${project%.git}"
        echo "${group}/${project}"
    done < "$GITSERVER_FILE" | sort -u
}

# ── 从 gitserver.txt 匹配项目 URL ─────────────────────────

get_project_url() {
    local project_name="$1"
    local url=""

    url=$(grep "/${project_name}\.git" "$GITSERVER_FILE" 2>/dev/null | head -1)
    if [[ -z "$url" ]]; then
        url=$(grep "/${project_name}$" "$GITSERVER_FILE" 2>/dev/null | head -1)
    fi
    if [[ -z "$url" ]]; then
        url=$(grep "$project_name" "$GITSERVER_FILE" 2>/dev/null | head -1)
    fi

    url=$(echo "$url" | xargs)
    if [[ -z "$url" || ! "$url" =~ ^https?:// ]]; then
        return 1
    fi
    echo "$url"
}

# ── 检测主分支 ─────────────────────────────────────────────

detect_main_branch() {
    if git show-ref --verify --quiet refs/remotes/origin/master; then
        echo "master"
    elif git show-ref --verify --quiet refs/remotes/origin/main; then
        echo "main"
    else
        local default_branch
        default_branch=$(git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's@^refs/remotes/origin/@@')
        echo "${default_branch:-master}"
    fi
}

# ── 克隆或拉取项目 ─────────────────────────────────────────

clone_or_pull_project() {
    local project_name="$1"
    local project_url="$2"

    if [[ -d "$project_name" ]]; then
        if [[ ! -d "$project_name/.git" ]]; then
            error_exit "目录 '$project_name' 存在但不是 git 仓库"
        fi
        info_msg "项目 '$project_name' 已存在，执行拉取..."
        cd "$project_name" || error_exit "无法进入 $project_name"
        if git pull; then
            success_msg "拉取成功"
        else
            warning_msg "拉取可能有冲突，请手动检查"
        fi
        cd .. || error_exit "无法返回上级目录"
    else
        info_msg "克隆 '$project_name' ..."
        if git clone "$project_url"; then
            success_msg "克隆成功"
        else
            error_exit "克隆失败: $project_url"
        fi
    fi
}

# ── 切换分支 ───────────────────────────────────────────────

switch_branch() {
    local project_name="$1"
    local branch_name="feature/$2"

    cd "$project_name" || error_exit "无法进入 $project_name"
    git fetch origin --quiet 2>/dev/null

    info_msg "切换 '$project_name' → '$branch_name'"

    if git show-ref --verify --quiet refs/heads/"$branch_name"; then
        git checkout "$branch_name" && success_msg "已切换到本地分支 '$branch_name'"
    elif git show-ref --verify --quiet refs/remotes/origin/"$branch_name"; then
        git checkout -b "$branch_name" origin/"$branch_name" && success_msg "已从远程创建并切换到 '$branch_name'"
    else
        local base
        base=$(detect_main_branch)
        info_msg "基于 '$base' 创建新分支..."
        git checkout "$base" 2>/dev/null && git pull origin "$base" --quiet 2>/dev/null
        git checkout -b "$branch_name" && success_msg "已创建新分支 '$branch_name'"
    fi

    cd .. || error_exit "无法返回上级目录"
}

# ── 显示 banner ─────────────────────────────────────────────

show_banner() {
    echo ""
    echo -e "${CYAN}${BOLD}  ┌─────────────────────────────────────┐${NC}"
    echo -e "${CYAN}${BOLD}  │     Git 项目交互式选择工具          │${NC}"
    echo -e "${CYAN}${BOLD}  └─────────────────────────────────────┘${NC}"
    echo ""
}

# ── 步骤1: 输入分支号 ──────────────────────────────────────

input_branch_name() {
    echo -e "${BLUE}${BOLD}  ▶ 步骤 1/2: 输入分支号${NC}"
    echo -e "${DIM}    例如: cd-1232, fix-login, JIRA-456${NC}"
    echo ""
    while true; do
        read -rp "  分支号: " branch_name
        branch_name="${branch_name#"${branch_name%%[![:space:]]*}"}"
        branch_name="${branch_name%"${branch_name##*[![:space:]]}"}"
        if [[ -n "$branch_name" ]]; then
            echo -e "  ${GREEN}✓${NC} 分支号: ${BOLD}${branch_name}${NC}  →  分支: ${BOLD}feature/${branch_name}${NC}"
            echo ""
            break
        fi
        echo -e "  ${RED}请输入有效的分支号${NC}"
    done
}

# ── 步骤2: 选择项目 ────────────────────────────────────────

select_projects() {
    echo -e "${BLUE}${BOLD}  ▶ 步骤 2/2: 选择项目${NC}"
    echo -e "${DIM}    TAB 多选 | 输入关键词搜索 | Enter 确认${NC}"
    echo ""

    local project_list
    project_list=$(parse_projects)

    local tmpsel tmpall toggle_script preview_script
    tmpsel=$(mktemp /tmp/gitselect_sel.XXXXXX)
    tmpall=$(mktemp /tmp/gitselect_all.XXXXXX)
    toggle_script=$(mktemp /tmp/gitselect_toggle.XXXXXX)
    preview_script=$(mktemp /tmp/gitselect_preview.XXXXXX)

    : > "$tmpsel"
    echo "$project_list" > "$tmpall"

    cat > "$toggle_script" << 'TEOF'
#!/bin/bash
tmpfile="$1"; item="$2"
if grep -qxF "$item" "$tmpfile" 2>/dev/null; then
    grep -vxF "$item" "$tmpfile" > "${tmpfile}.tmp" && mv "${tmpfile}.tmp" "$tmpfile"
else
    echo "$item" >> "$tmpfile"
fi
TEOF

    cat > "$preview_script" << 'PEOF'
#!/bin/bash
tmpfile="$1"
if [ -s "$tmpfile" ]; then
    count=$(wc -l < "$tmpfile" | tr -d ' ')
    printf '\033[1;36m── 已选项目 (%d) ──────────────────\033[0m\n' "$count"
    echo ''
    idx=0
    while IFS= read -r item; do
        idx=$((idx+1))
        proj="${item#*/}"
        printf '\033[0;32m  %2d. \033[0;36m%s\033[0m\n' "$idx" "$proj"
    done < "$tmpfile"
else
    printf '\033[2m  (用 TAB 选择项目)\033[0m\n'
fi
PEOF

    selected=$(echo "$project_list" | fzf --multi \
        --height=80% \
        --layout=reverse \
        --border=rounded \
        --prompt="搜索项目 > " \
        --header="TAB 选择/取消 | Ctrl-A 全选 | Ctrl-D 取消全选 | Enter 确认" \
        --bind "tab:toggle+execute-silent(bash $toggle_script $tmpsel {})+clear-query+refresh-preview" \
        --bind "ctrl-a:select-all+execute-silent(cp $tmpall $tmpsel)+clear-query+refresh-preview" \
        --bind "ctrl-d:deselect-all+execute-silent(: > $tmpsel)+clear-query+refresh-preview" \
        --preview "bash $preview_script $tmpsel" \
        --preview-window=right:40%:border-left \
        --color='fg:#d0d0d0,fg+:#ffffff,bg+:#3a3a3a,hl:#5fafff,hl+:#5fafff,pointer:#ff6b6b,marker:#87ff5f,header:#707070,preview-bg:#1a1a2e' \
        --marker='✓ ' \
        --pointer='▶')

    rm -f "$tmpsel" "$tmpall" "$toggle_script" "$preview_script"

    if [[ -z "$selected" ]]; then
        echo -e "  ${RED}未选择任何项目，退出${NC}"
        exit 0
    fi

    selected_projects=()
    while IFS= read -r item; do
        local proj="${item#*/}"
        selected_projects+=("$proj")
    done <<< "$selected"

    echo -e "  ${GREEN}✓${NC} 已选择 ${BOLD}${#selected_projects[@]}${NC} 个项目:"
    for p in "${selected_projects[@]}"; do
        echo -e "    ${CYAN}•${NC} $p"
    done
    echo ""
}

# ── 确认并执行 ──────────────────────────────────────────────

confirm_and_execute() {
    echo -e "${BOLD}  ┌─ 执行摘要 ─────────────────────────────┐${NC}"
    echo -e "  │ 工作目录:   ${CYAN}${branch_name}/${NC}"
    echo -e "  │ 分支:       ${CYAN}feature/${branch_name}${NC}"
    echo -e "  │ 基础分支:   ${CYAN}自动检测${NC}"
    echo -e "  │ 项目数量:   ${CYAN}${#selected_projects[@]}${NC}"
    echo -e "  │ 项目列表:"
    for p in "${selected_projects[@]}"; do
        echo -e "  │   ${CYAN}• ${p}${NC}"
    done
    echo -e "${BOLD}  └─────────────────────────────────────────┘${NC}"
    echo ""
    read -rp "  确认执行? [Y/n]: " confirm
    confirm=$(echo "$confirm" | tr '[:upper:]' '[:lower:]')

    if [[ "$confirm" == "n" || "$confirm" == "no" ]]; then
        echo -e "  ${YELLOW}已取消${NC}"
        exit 0
    fi

    echo ""
    echo -e "${BOLD}  ═══════════════════════════════════════${NC}"
    echo -e "${BOLD}  开始执行...${NC}"
    echo -e "${BOLD}  ═══════════════════════════════════════${NC}"
    echo ""

    # 创建并进入工作目录
    if [[ ! -d "$branch_name" ]]; then
        mkdir -p "$branch_name" || error_exit "无法创建目录 '$branch_name'"
        success_msg "目录 '$branch_name' 创建成功"
    fi
    cd "$branch_name" || error_exit "无法进入目录 '$branch_name'"

    # 处理每个项目
    for project in "${selected_projects[@]}"; do
        echo ""
        info_msg "━━━ 处理项目: $project ━━━"

        local project_url
        project_url=$(get_project_url "$project")
        if [[ $? -ne 0 ]]; then
            warning_msg "未找到项目 '$project' 的 URL，跳过"
            continue
        fi
        info_msg "URL: $project_url"

        clone_or_pull_project "$project" "$project_url"
        switch_branch "$project" "$branch_name"
    done

    local target_dir
    target_dir="$(pwd)"

    echo ""
    success_msg "所有操作完成！"
    info_msg "工作目录: ${target_dir}"

    # 如果通过 source 调用，直接留在目标目录
    if [[ -n "$_GITSELECT_SOURCED" ]]; then
        return 0 2>/dev/null
    else
        # 非 source 调用，写入目标路径供 cd 使用
        echo "$target_dir" > /tmp/.gitselect_target
        echo ""
        info_msg "执行以下命令进入工作目录:"
        echo -e "  ${BOLD}cd ${target_dir}${NC}"
    fi
}

# ── 主流程 ──────────────────────────────────────────────────

# 检测是否通过 source 调用
if [[ "${BASH_SOURCE[0]}" != "${0}" ]] || [[ -n "$ZSH_EVAL_CONTEXT" && "$ZSH_EVAL_CONTEXT" =~ :file$ ]]; then
    _GITSELECT_SOURCED=1
fi

main() {
    check_dependencies
    show_banner
    input_branch_name
    select_projects
    confirm_and_execute
}

main
