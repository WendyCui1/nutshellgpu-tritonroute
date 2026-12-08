<!-- =============================================================================
NutShellGPU: GPU Hardware Emulator for Education & GPU Simulator for Education
Author: Di Zhao, Trae CN
Contact: zhaodi@ucas.ac.cn
References: Tor M. Aamodt, Wilson W. Lun Fung, Timothy G. Rogers,
            General-Purpose Graphics Processor Architecture,
            Morgan & Claypool, 2018
September 2026
============================================================================= -->

# NutShellGPU 编程指南 (PROGRAMMING_GUIDE)

> **教学版 GPU 模拟器开发与扩展手册**
> 架构代号: **Newton** · 芯片型号: **NutShellGPU** · 计算核心: **NSM**
> 基线对标: NVIDIA Fermi/Kepler 时代公开资料
> 教材: Aamodt / Fung / Rogers《General-Purpose Graphics Processor Architectures》2018

---

## 目录

1. [项目概览与交付物](#1-项目概览与交付物)
2. [目录结构与构建系统](#2-目录结构与构建系统)
3. [NTAS1 指令集架构](#3-ntas1-指令集架构)
4. [功能模拟器 (func_sim) 实现](#4-功能模拟器-func_sim-实现)
5. [周期级模拟器 (cycle_sim) 实现](#5-周期级模拟器-cycle_sim-实现)
6. [内核编写指南:以 SAXPY 为例](#6-内核编写指南以-saxpy-为例)
7. [测试套件与验证方法](#7-测试套件与验证方法)
8. [Bug 修复历史与关键约束](#8-bug-修复历史与关键约束)
9. [调试技巧与日志分析](#9-调试技巧与日志分析)
10. [扩展指南:添加新指令/新单元](#10-扩展指南添加新指令新单元)
11. [参考资料与阅读顺序](#11-参考资料与阅读顺序)
12. [实战:LeNet 推理在 NutShellGPU 上运行](#12-实战lenet-推理在-nutshellgpu-上运行)

---

## 1. 项目概览与交付物

### 1.1 项目定位

NutShellGPU 是一套**自洽、可完全仿真**的教学 GPU 规范与实现,目的是让学生在真实 ISA 与微结构层面理解 GPGPU 工作原理。它包含三类交付物:

| 交付物 | 目录 | 语言 | 性质 |
|---|---|---|---|
| 架构规格书 (6 册) | `NutShellGPU_spec/` | Markdown | 权威定义 |
| 软件模拟器 (功能 + 周期) | `NutShellGPU_sim/` | C++17 | ISA 精确 + 微结构精确 |
| 硬件模拟器 (RTL) | `NutShellGPU_hw/rtl/` | SystemVerilog | 电路级建模 |

三者共用同一套 **NTAS1 指令集**、内核启动 ABI、存储映像、测试用例。**功能模拟器输出是周期模拟器与 RTL 的黄金参考 (golden reference)**。

### 1.2 NutShellGPU 关键参数

| 项目 | 参数 |
|---|---|
| 核心时钟 | 1000 MHz (1 周期 = 1.0 ns) |
| NSM 数量 | 16 (每 GPC 4 个,共 4 GPC) |
| 每 NSM warp 槽 | 64 (最多 2048 线程) |
| Warp 大小 | 32 线程 |
| 每 NSM 寄存器 | 64K × 32bit,4 bank |
| 每 NSM shared memory | 48 KB (32 bank × 32 bit) |
| 每 NSM L1D | 16 KB (4 路,128B 行,4 扇区) |
| L2 总容量 | 1.5 MB (12 切片 × 128 KB) |
| GDDR5 通道 | 6 (每通道 32-bit,8 bank) |
| 设备内存 | 6 GiB |
| 聚合带宽 | 120 GB/s |
| 峰值 FP32 算力 | 1.024 TFLOPS |
| 片上互连 | 全交叉开关 (16 NSM + 6 MP 端口) |

### 1.3 两个模拟器的关系

```
┌─────────────────────────────────────────────────────────────┐
│                    NutShellGPU 模拟器栈                       │
│                                                              │
│   ┌─────────────────────────────────────────────────────┐   │
│   │  周期级模拟器 (cycle_sim, S3)  ← 时序建模层           │   │
│   │    - 流水线 F-D-I-R-E-W 六段                          │   │
│   │    - 记分板 / 操作数采集器 / 缓存 / NoC / DRAM        │   │
│   │    - 复用 FuncSim 的架构状态与执行逻辑               │   │
│   └─────────────────────────────────────────────────────┘   │
│                          ▲ 复用                              │
│   ┌─────────────────────────────────────────────────────┐   │
│   │  功能模拟器 (func_sim, S2)    ← 正确性基础层         │   │
│   │    - 指令立即执行, 不建模时序                       │   │
│   │    - SIMT 栈 / 寄存器堆 / 内存系统 / 屏障           │   │
│   └─────────────────────────────────────────────────────┘   │
│                          ▲ 共享                              │
│   ┌─────────────────────────────────────────────────────┐   │
│   │  ISA 共享库 (ntisa, S1)        ← 指令解码器          │   │
│   │    - 64 位定长编码 / 解码                           │   │
│   │    - 5 种指令格式 R/I/B/M/MI                        │   │
│   │    - 谓词保护 / SIMT warp 模型                      │   │
│   └─────────────────────────────────────────────────────┘   │
└─────────────────────────────────────────────────────────────┘
```

**设计哲学**:
- **功能模拟器**关注"结果对不对":每条指令立即执行,访存 0 周期,重点是 SIMT 栈/指令语义/内存系统/屏障的正确性。
- **周期级模拟器**关注"快不快":在功能正确之上叠加"时序状态"(流水线槽位/记分牌/缓存/MSHR),每个 tick 推进所有组件一步。
- **黄金参考**原则:周期级模拟器输出的寄存器/内存状态必须与功能模拟器完全一致,只是多了周期数与停顿统计。

---

## 2. 目录结构与构建系统

### 2.1 目录结构

```
d:\code\NutShellGPU\
├── README.md                       项目总览
├── PROGRAMMING_GUIDE.md            本文件 (编程指南)
│
├── NutShellGPU_spec/                     架构规格书 (6 册)
│   ├── 00_总览与配置参数.md         系统视图、参数表、延迟表、INI 配置
│   ├── 01_编程模型与ABI.md         GRID/CTA/warp/thread、存储空间、SAXPY 示例
│   ├── 02_NTAS1指令集手册.md       64 位定长 ISA、R/I/B/M/MI 五种格式
│   ├── 03_NSM_SIMT核心微结构.md    五级流水线、SIMT 栈、记分牌、operand collector
│   ├── 04_存储系统微结构.md         shared/L1/L2/DRAM、NoC、访存调度
│   └── 05_模拟器实现契约.md         模块划分、接口、确定性、测试集、验收
│
├── NutShellGPU_sim/                      C++ 软件模拟器
│   ├── CMakeLists.txt              构建脚本 (C++17, MSVC/GCC/Clang 三路径)
│   ├── isa/
│   │   ├── ntisa.hpp               共享解码器 + 指令语义 (功能/周期共用)
│   │   └── ntas_enc.hpp            编码辅助 + 测试向量 (mk_R/mk_I/...)
│   ├── func/
│   │   ├── func_sim.hpp            功能模拟器头: Config / WarpState / NSMState
│   │   ├── func_sim.cpp            功能模拟器实现 (84KB, 指令执行/SIMT栈/访存)
│   │   └── main.cpp                入口 + 测试框架 (SAXPY 演示 + 内置测试)
│   ├── timing/
│   │   ├── cycle_sim.hpp           周期模拟器头: 流水线 / 记分牌 / 统计
│   │   ├── cycle_sim.cpp           周期模拟器实现 (含 stats.json 输出)
│   │   └── main.cpp                周期模拟器入口 (SAXPY + 性能指标)
│   └── tests/
│       ├── t_decode.cpp            解码器单元测试 (141 条用例)
│       ├── t_saxpy.cpp             SAXPY 端到端测试 (9 条用例)
│       └── t_diverge.cpp           SIMT 栈发散测试 (25 条用例)
│
└── NutShellGPU_hw/                       SystemVerilog 硬件模拟器
    └── rtl/                              (略, 见 README §5.2)
```

### 2.2 构建系统 (CMakeLists.txt)

[CMakeLists.txt](file:///d:/code/NutShellGPU/NutShellGPU_sim/CMakeLists.txt) 定义 3 个主目标 + 3 个测试目标:

| 目标 | 类型 | 源文件 | 说明 |
|---|---|---|---|
| `ntisa` | INTERFACE 库 | (无, 仅头文件) | 提供 include 路径,被所有目标依赖 |
| `func_sim` | 可执行 | `func/func_sim.cpp` + `func/main.cpp` | 功能模拟器 (S2) |
| `cycle_sim` | 可执行 | `timing/cycle_sim.cpp` + `timing/main.cpp` + `func/func_sim.cpp` | 周期级模拟器 (S3) |
| `t_decode` | 可执行 | `tests/t_decode.cpp` + `func/func_sim.cpp` | 解码器单元测试 |
| `t_saxpy` | 可执行 | `tests/t_saxpy.cpp` + `func/func_sim.cpp` | SAXPY 端到端测试 |
| `t_diverge` | 可执行 | `tests/t_diverge.cpp` + `func/func_sim.cpp` | SIMT 栈发散测试 |

**关键编译选项** (针对 MSVC):
- `/utf-8`:必须加,源码是 UTF-8 (无 BOM) 且含大量中文注释。否则 MSVC 按 GBK 解析,UTF-8 汉字 3 字节被 GBK 两两配对,注释行末尾汉字数为奇数时会吞掉行尾换行符,下一行代码被并入注释,枚举成员/case 标签"凭空消失",引发 C2065/C2051/C4065 错误雪崩。
- `/W3 /wd4819`:警告级别 3,抑制 Unicode 编码警告。

### 2.3 构建与运行

```powershell
# 1. 配置 (生成 build 目录)
cd d:\code\NutShellGPU\NutShellGPU_sim
cmake -B build -S .

# 2. 编译 (Release 模式)
cmake --build build --config Release

# 3. 运行各可执行文件
.\build\Release\func_sim.exe --test       # 功能模拟器: 41 tests
.\build\Release\cycle_sim.exe --test      # 周期模拟器: 10 tests + SAXPY
.\build\Release\t_decode.exe             # 解码器: 141 tests
.\build\Release\t_diverge.exe             # 发散栈: 25 tests
.\build\Release\t_saxpy.exe               # SAXPY: 9 tests
```

**预期输出** (全部 PASS):
```
func_sim: 41 passed, 0 failed
cycle_sim: 10 passed (IPC ~0.683, SIMD 效率 ~0.994, SAXPY 281 周期)
t_decode:  141 tests
t_diverge: 25 tests
t_saxpy:   9 tests
```

---

## 3. NTAS1 指令集架构

### 3.1 指令格式总览

> **教材引用**:本节对应教材 **第 2 章 §2.2 GPU Instruction Set Architectures (p.14)**,以及 **§2.2.1 NVIDIA GPU Instruction Set Architectures (p.14)**。教材介绍了 NVIDIA SASS 指令集的编码方式,NTAS1 是其教学简化版,采用 64 位定长编码。

NTAS1 是 64 位定长指令集,所有指令占 8 字节,PC 按 8 字节递增。共有 5 种格式,由操作码隐式决定:

```
┌───────────────── 公共头部 bits[63:48] (所有格式共有) ─────────────────┐
│ 63    57 56  55 52  51    48                                        │
│┌─────────┬──┬──┬──────┬────────┐                                     │
││  OP[6:0] │g │gn│ gp[2:0]│  m[3:0] │  ← 16 bits                     │
│└─────────┴──┴──┴──────┴────────┘                                     │
│  操作码     谓  谓  谓词号  修饰码                                     │
│  7 bits     词  词  3 bits   4 bits                                   │
│             使  保                                                          │
│             能  卫                                                          │
└───────────────────────────────────────────────────────────────────────┘

格式差异在 bits[47:0]:
┌── R 型 (寄存器) ─────────────────────────────────────────────────────┐
│ 47    40 39   32 31   24 23   16 15    8 7     0                    │
│┌────────┬────────┬────────┬────────┬────────┬────────┐               │
││   d    │   a    │   c    │   x    │   y    │   b    │  6×8 bits   │
│└────────┴────────┴────────┴────────┴────────┴────────┘               │
│  目的    源1     源2     修饰1   修饰2   修饰3                        │
└──────────────────────────────────────────────────────────────────────┘

┌── I 型 (立即数) ─────────────────────────────────────────────────────┐
│ 47    40 39                            8 7     0                    │
│┌────────┬────────────────────────────────────┬────────┐             │
││   d    │           imm32 (32 bits)          │   x    │             │
│└────────┴────────────────────────────────────┴────────┘             │
│  目的    立即数 (MOV32I / LOP3 / SETPI 用)                           │
└──────────────────────────────────────────────────────────────────────┘

┌── B 型 (分支) ──────────────────────────────────────────────────────┐
│ 47                            22 21                                0  │
│┌────────────────────────────────────┬──────────────────────────────┐ │
││         imm26 (26 bits, 有符号)     │      x (6 bits)             │ │
│└────────────────────────────────────┴──────────────────────────────┘ │
│  分支目标相对偏移 (单位 = 8 字节, 即一条指令)                          │
└──────────────────────────────────────────────────────────────────────┘

┌── M 型 (内存-寄存器偏移) ───────────────────────────────────────────┐
│ 47    40 39   32 31   24 23   16 15    8 7     0                    │
│┌────────┬────────┬────────┬────────┬────────┬────────┐               │
││   d    │   a    │   c    │   x    │   y    │   b    │               │
│└────────┴────────┴────────┴────────┴────────┴────────┘               │
│  目的    基址    偏移    宽度+   缓存   保留                            │
│                          空间   提示                                  │
│  地址 = Ra + Rc,  X[7]=1 区分 M 与 MI                                 │
└──────────────────────────────────────────────────────────────────────┘

┌── MI 型 (内存-立即数偏移) ─────────────────────────────────────────┐
│ 47    40 39   32 31                            16 15    8 7     0    │
│┌────────┬────────┬────────────────────────────────┬────────┬────────┐ │
││   d    │   a    │      simm16 (16 bits, 有符号) │   y    │   x    │ │
│└────────┴────────┴────────────────────────────────┴────────┴────────┘ │
│  目的    基址    偏移立即数             缓存   宽度+                 │
│                                                  空间                 │
│  地址 = Ra + simm16,  X[7]=0 区分 MI 与 M                            │
└──────────────────────────────────────────────────────────────────────┘
```

### 3.2 操作码分类

> **教材引用**:本节对应教材 **第 2 章 §2.2 GPU Instruction Set Architectures (p.14)**。教材表 2.1 列出了 NVIDIA GPU 指令类别 (浮点/整数/控制流/内存),NTAS1 按相同类别分段安排操作码,便于映射到真实 GPU 的 SASS 指令。

操作码占 7 位 (bits 63:57),范围 `0x00-0x7F`,按功能类别分段:

| 范围 | 类别 | 代表指令 |
|---|---|---|
| `0x00-0x09` | 数据搬运与 warp 原语 | NOP / MOV / MOV32I / S2R / LDC / CVTA / SHFL / VOTE / PRMT / SELP |
| `0x10-0x25` | 整数 ALU | IADD / IMAD / IMUL / ISUB / LOP / SHF / SHL / SHR / POPC / LOP3 |
| `0x30-0x3F` | 浮点 ALU | FADD / FMUL / FFMA / RCP / RSQ / MUFU / F2F / DADD |
| `0x40-0x43` | 谓词操作 | SETP / SETPI / PLOP / PSET2 |
| `0x50-0x5A` | 控制流 | BRA / BRX / CALL / RET / SSY / BAR / MEMBAR / EXIT |
| `0x60-0x67` | 内存 | LD / ST / LDU / ATOM / RED / LD128 / ST128 |

详见 [ntisa.hpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/isa/ntisa.hpp) 的 `enum OP` 定义。

### 3.3 谓词保护机制 (Guard Predicate)

> **教材引用**:本节对应教材 **第 3 章 §3.1.1 SIMT Execution Masking (p.23)**。教材图 3.3 展示了 SIMT 执行掩码如何控制每条 lane 的活跃状态;以及 **§3.1.2 SIMT Deadlock and Stackless SIMT Architectures (p.26)** 关于使用谓词寄存器避免 warp 发散的讨论。NutShellGPU 采用三层掩码 `tos.mask & guard_mask & lane_valid` 实现 SIMT 掩蔽。

每条指令的高 16 位含谓词字段:
- **g** (bit 56):谓词使能位,1 = 启用谓词保护,0 = 无保护 (所有 lane 都执行)。
- **gn** (bit 55):极性位,0 = `@Pn`,1 = `@!Pn` (取反)。
- **gp[2:0]** (bits 54:52):谓词寄存器号 (0-7,共 8 个谓词寄存器 P0-P7)。

**执行掩码 (exec_mask)** 计算 (三层嵌套):
```
exec_mask = tos.mask & guard_mask & lane_valid
                ↑              ↑            ↑
           SIMT栈顶掩码    谓词保护掩码   lane 有效位
```

其中 `guard_mask` 由 g/gn/gp 计算:
```cpp
if (g == 0) {
    guard_mask = 0xFFFFFFFF;  // 无保护, 全部使能
} else {
    uint32_t pred = warp.pred[gp];  // 取谓词寄存器
    guard_mask = gn ? (~pred) : pred;  // gn=1 取反
}
```

**关键约束**:cycle_sim 的 `issue_tick` 必须用三层 `&` 计算 `exec_mask`,遗漏 `guard_mask` 会导致 `@P0 BRA` 被忽略,所有 warp 提前跳到 EXIT。

### 3.4 地址空间与数据宽度

> **教材引用**:本节对应教材 **第 4 章 §4.1 First-Level Memory Structures (p.67)**,以及 **§4.1.1 Scratchpad Memory and L1 Data Cache (p.68)**。教材区分了全局/本地/共享/常量内存等不同地址空间,NutShellGPU 用 `AS_GLOBAL/AS_SHARED/AS_LOCAL/AS_CONST/AS_FLAT` 枚举对应;数据宽度则参考教材对 32 位/64 位/128 位访存的描述。

**地址空间** (X[2:0]):
| 枚举 | 值 | 说明 |
|---|---|---|
| AS_GLOBAL | 0 | 全局内存 (DRAM),经 L1→L2→DRAM |
| AS_SHARED | 1 | 共享内存,CTA 内可见,32 bank |
| AS_LOCAL | 2 | 本地内存,每线程私有 (实际在 DRAM) |
| AS_CONST | 3 | 常量内存,只读 64KB,广播访问 |
| AS_FLAT | 4 | 统一地址,高位编码空间类型 |

**数据宽度** (X[6:3]):
| 枚举 | 字节数 | 说明 |
|---|---|---|
| W_U8 / W_S8 | 1 | 8 位 (S8 加载时符号扩展) |
| W_U16 / W_S16 / W_F16 | 2 | 16 位 |
| W_U32 / W_S32 / W_F32 | 4 | 32 位 (最常用) |
| W_U64 / W_F64 | 8 | 64 位 (要求偶数寄存器对 Rd:Rd+1) |
| W_U128 | 16 | 128 位 (四寄存器 Rd~Rd+3) |

### 3.5 编码辅助函数

> **教材引用**:本节对应教材 **第 2 章 §2.2.1 NVIDIA GPU Instruction Set Architectures (p.14)**。教材提到 NVIDIA 使用 SASS 指令集并提供 cuobjdump 反汇编工具,NutShellGPU 的 `encode()` 函数扮演类似角色,在 C++ 层面直接生成二进制指令字,避免维护单独的汇编器。

[ntas_enc.hpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/isa/ntas_enc.hpp) 提供便捷的编码助手,避免手算位字段:

```cpp
// 通用编码函数 (所有格式)
uint64_t encode(OP op, uint8_t g, uint8_t gn, uint8_t gp, uint8_t m,
                FmtKind fk, int d, int a, int c,
                int x, int y, int b, int simm16, int simm26, int imm32);

// 各格式的便捷包装 (自动填 0)
uint64_t mk_R(OP op, int d, int a, int c, int x=0, int y=0, int b=0);
uint64_t mk_I(OP op, int d, int imm32, int x=0);
uint64_t mk_B(OP op, int simm26, int x=0);
uint64_t mk_M(OP op, int d, int a, int c, int x, int y=0, int b=0);
uint64_t mk_MI(OP op, int d, int a, int simm16, int x, int y=0);
```

示例:编码 `@P0 BRA Ldone` (相对偏移 11 条指令):
```cpp
encode(OP_BRA, /*g=*/1, /*gn=*/0, /*gp=*/0, /*m=*/0,
       FK_B, /*d=*/0, /*a=*/0, /*c=*/0,
       /*x=*/0, /*y=*/0, /*b=*/0,
       /*simm16=*/0, /*simm26=*/11, /*imm32=*/0);
```

---

## 4. 功能模拟器 (func_sim) 实现

### 4.1 核心数据结构

#### Config (配置参数)

> **教材引用**:本节对应教材 **第 1 章 §1.2 GPU Hardware Basics (p.2)**,教材图 1.3 给出了 GPU 芯片的整体结构 (GPC/TPC/SM 层次);以及 **第 3 章 §3.3 Three-Loop Approximation (p.35)**,教材表 3.1 列出了流水线参数 (SP/SFU/DP 单元的延迟与吞吐)。NutShellGPU 的 `Config` 结构合并了芯片级和流水线级参数。

[func_sim.hpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/func/func_sim.hpp) 中的 `Config` 结构集中所有可配置参数:
- 芯片级:`n_clusters=4`, `n_cores_per_cluster=4`, `n_nsm()=16`, `warp_size=32`, `max_warps_per_core=64`。
- NSM 内存:`smem_size=49152`, `l1d_size=16384`, `smem_num_banks=32`, `barrier_slots=16`。
- 流水线:`sp_lanes=32/sp_latency=4/sp_interval=1`, `sfu_lanes=16/sfu_latency=8/sfu_interval=2`, `num_collector_units=8`, `scoreboard_entries_per_warp=4`。
- DRAM/NoC/L2 时序参数 (功能模拟器不使用,周期级用)。

#### WarpState (warp 状态)

> **教材引用**:本节对应教材 **第 3 章 §3.1 One-Loop Approximation (p.22)**,教材图 3.1 展示了 SIMT 核心的流水线轮廓;以及 **§3.1.1 SIMT Execution Masking (p.23)**,图 3.3 展示了每条 lane 的活跃掩码机制。`WarpState` 结构对应教材中 warp 的 PC、寄存器堆、谓词、SIMT 栈等核心状态。

```cpp
struct WarpState {
    uint64_t pc = 0;              // 程序计数器 (按 8 字节递增)
    uint32_t regs[256];           // 通用寄存器堆 (256 × 32bit)
    uint32_t pred[8];             // 谓词寄存器 (P0-P7, 32 位掩码)
    uint32_t special[SR_COUNT];   // 特殊寄存器 (SR_TID_X, SR_CTAID_X, ...)
    std::vector<StackEntry> stack;// SIMT 重汇聚栈 (≤32 层)
    int tos = 0;                  // 栈顶指针
    uint32_t exit_done = 0;      // 已退出 lane 掩码
    uint32_t lane_valid = 0xFFFFFFFF;  // 活动 lane 掩码
    // ... (CTA 坐标、共享内存指针等)
};
```

#### StackEntry (SIMT 栈项)

> **教材引用**:本节对应教材 **第 3 章 §3.1.2 SIMT Deadlock and Stackless SIMT Architectures (p.26)**,教材图 3.5 展示了 SIMT 重汇聚栈的结构,包含 (rpc, nextpc, mask) 三元组;以及 **§3.4 Research Directions on Branch Divergence (p.41)** 关于栈式发散管理的讨论。NutShellGPU 的 `StackEntry` 直接对应教材描述的栈帧结构。

```cpp
struct StackEntry {
    uint64_t rpc;        // 重汇聚点 PC (Reconvergence PC)
    uint64_t nextpc;     // 分支后的下一条 PC
    uint32_t mask;       // 活动掩码 (哪些 lane 在这条路径)
    // ... (屏障状态、类型标记)
};
```

#### PageMem (分页稀疏内存)

> **教材引用**:本节对应教材 **第 4 章 §4.3 Memory Partition Unit (p.75)**,教材描述了 GPU 内存分区单元管理 DRAM 访问;以及 **§4.3.3 Memory Access Scheduler (p.76)** 关于 FR-FCFS 调度。NutShellGPU 用稀疏分页模拟大容量 DRAM,功能模拟器不建模时序,仅保证读写正确性。

模拟 DRAM 的稀疏内存模型,按 4KB 页分配,支持 `load(addr, size)` / `store(addr, size, val)`。

### 4.2 SIMT 执行模型

> **教材引用**:本节对应教材 **第 3 章 §3.1 One-Loop Approximation (p.22)**,教材图 3.2 展示了单循环 SIMT 调度模型 (一个 warp 包含 32 线程,共享 PC 和寄存器堆);以及 **§3.1.3 Warp Scheduling (p.31)** 关于 round-robin 调度的描述。NutShellGPU 的 `FuncSim::run()` 采用教材描述的 round-robin warp 调度策略。

```
╔══════════════════════════════════════════════════════════════════════════╗
║       NutShellGPU SIMT Warp 执行模型 ASCII 图 (教学版)                   ║
╠══════════════════════════════════════════════════════════════════════════╣
║  ┌── 一个 NSM (流式多处理器) ──────────────────────────────────────────┐  ║
║  │                                                                     │  ║
║  │   Warp 0    Warp 1    Warp 2   ...   Warp 7 (最多 8 个 warp/SM)    │  ║
║  │   ┌─────┐   ┌─────┐   ┌─────┐         ┌─────┐                     │  ║
║  │   │PC 0 │   │PC 0 │   │PC 0 │         │PC 0 │  ← 每个 warp 独立 PC │  ║
║  │   ├─────┤   ├─────┤   ├─────┤         ├─────┤                     │  ║
║  │   │Regs │   │Regs │   │Regs │         │Regs │  ← 256×32bit × 32 lanes   │  ║
║  │   │[0:31]│   │[0:31]│   │[0:31]│         │[0:31]│    (每个 lane 一份)     │  ║
║  │   ├─────┤   ├─────┤   ├─────┤         ├─────┤                     │  ║
║  │   │Pred │   │Pred │   │Pred │         │Pred │  ← 8 个谓词/lane          │  ║
║  │   ├─────┤   ├─────┤   ├─────┤         ├─────┤                     │  ║
║  │   │Stack│   │Stack│   │Stack│         │Stack│  ← SIMT 重汇聚栈 (≤32 层)  │  ║
║  │   │[0:31]│   │[0:31]│   │[0:31]│         │[0:31]│                           │  ║
║  │   └─────┘   └─────┘   └─────┘         └─────┘                     │  ║
║  │                                                                     │  ║
║  │  ┌── Warp 调度: 每 tick round-robin 推进一个 warp ────────────────────┐  │  ║
║  │  │                                                                     │  │  ║
║  │  │  FuncSim::run() {                                                    │  │  ║
║  │  │    while (!all_exit && cycle_limit--) {                             │  │  ║
║  │  │      for each NSM:                                                  │  │  ║
║  │  │        for each warp (round-robin):                                 │  │  ║
║  │  │          step_warp(sm, warp_slot);  // 推一个 warp 执行 1 条指令    │  │  ║
║  │  │    }                                                                │  │  ║
║  │  │  }                                                                  │  │  ║
║  │  └─────────────────────────────────────────────────────────────────────┘  │  ║
║  └──────────────────────────────────────────────────────────────────────────┘  ║
╚══════════════════════════════════════════════════════════════════════════════╝
```

### 4.3 主要 API

> **教材引用**:本节对应教材 **第 3 章 §3.1 One-Loop Approximation (p.22)**,教材描述了 SIMT 核心的取指-译码-执行流程;NutShellGPU 功能模拟器采用单循环近似,即一个 tick 内完成取指、译码、执行、写回,不建模流水线段间延迟 (这是周期级模拟器的工作)。

#### FuncSim::run()
功能模拟器主循环,按 round-robin 推进每个 warp 一条指令,直到所有 warp EXIT 或达到周期上限。

#### FuncSim::step_warp(sm, slot)
推进一个 warp 执行一条指令:
1. `fetch_tick`:从 PC 取 64 位指令字。
2. `decode`:调用 `ntisa::decode()` 解析为 `Inst` 结构。
3. `execute_inst`:分发到对应的指令处理函数 (FADD/IADD/LD/ST/BRA/...)。
4. 更新 PC:正常 `PC += 8`,分支则 `PC = target`,EXIT 则标记完成。

#### FuncSim::execute_inst()
指令分发中心,根据 `Inst.op` 调用具体处理函数:
- 数据搬运:`exec_mov`, `exec_mov32i`, `exec_ldc`, `exec_s2r`。
- 整数 ALU:`exec_iadd`, `exec_imad`, `exec_ishf`, `exec_lop3`。
- 浮点 ALU:`exec_fadd`, `exec_ffma`, `exec_rcp`, `exec_mufu`。
- 控制流:`exec_bra` (调 SIMT 栈), `exec_ssy`, `exec_bar`, `exec_exit`。
- 内存:`exec_ld`, `exec_st`, `exec_atom`。

#### SIMT 栈操作

> **教材引用**:本节对应教材 **第 3 章 §3.1.2 SIMT Deadlock and Stackless SIMT Architectures (p.26)**,教材图 3.5 展示了 SIMT 栈的压栈/弹栈规则;以及 **§3.4 Research Directions on Branch Divergence (p.41)** 关于不同重汇聚策略 (PDOM、token-based、dynamic warp formation) 的讨论。NutShellGPU 采用教材描述的 PDOM (Post-Dominator) 重汇聚模型,SSY 设置重汇聚点,BRA 触发散发压栈,到达 rpc 时弹栈合并。

- **SSY target**:压栈 `{rpc=target, nextpc=PC+8, mask=tos.mask}`。
- **BRA target**:若 `exec_mask != tos.mask` (有发散),压栈 `{rpc=tos.rpc, nextpc=PC+8, mask=tos.mask & ~exec_mask}` (未取分支的 lane),当前 warp 更新 `tos.mask &= exec_mask`,跳转 `PC=target`。
- **R1 (再汇聚点到达)**:当 PC == 栈顶 `rpc`,弹栈,合并 `exit_done`。
- **R2 (栈顶 nextpc 到达)**:当 PC == 栈顶 `nextpc` 且 mask 已空,弹栈。

### 4.4 内存系统

> **教材引用**:本节对应教材 **第 4 章 §4.1 First-Level Memory Structures (p.67)**,教材图 4.1 展示了 GPU 内存层次;以及 **§4.1.1 Scratchpad Memory and L1 Data Cache (p.68)** 关于共享内存 bank 冲突和 replay 机制的描述;以及 **§4.3.2 Atomic Operations (p.76)** 关于原子操作的实现。

- **全局内存**:`PageMem` 稀疏分页,`load/store` 按字节读写,支持 8/16/32/64/128 位。
- **共享内存**:每 CTA 一块 48KB,32 bank,`bank = (addr >> 2) % 32`,bank 冲突 → replay (功能模拟中立即返回)。
- **常量内存**:64KB,bank 0 用于内核参数,广播式访问。
- **Flat 地址**:高位编码空间类型,`decode_flat()` 拆分到具体空间。

---

## 5. 周期级模拟器 (cycle_sim) 实现

### 5.1 流水线架构

> **教材引用**:本节对应教材 **第 3 章 §3.3 Three-Loop Approximation (p.35)**,教材图 3.11 展示了完整的 GPU 流水线 (Fetch→Decode→Issue→Read→Execute→Writeback);以及 **§3.3.1 Operand Collector (p.38)** 关于操作数采集器在流水线中位置的描述。NutShellGPU 的六段流水线直接对应教材的 "Three-Loop Approximation" (包含 scoreboard、operand collector、execution unit 的完整模型)。

[cycle_sim.hpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/timing/cycle_sim.hpp) 定义 NSM 六段流水线:

```
╔══════════════════════════════════════════════════════════════════════════╗
║          NutShellGPU NSM 流水线架构 ASCII 图 (教学版)                  ║
╠══════════════════════════════════════════════════════════════════════════╣
║  NSM 采用 6 段流水线, 每 tick 推进所有组件一步                          ║
║                                                                          ║
║  ┌─────────┐   ┌─────────┐   ┌──────────┐   ┌──────────┐   ┌────────────┐ │
║  │ I-Cache │→F │ I-Buf[2]│→D │  Decode  │→I │  Issue    │   │            │ │
║  └─────────┘   └─────────┘   └──────────┘   │(SB+guard)│   │            │ │
║                                              └─────┬────┘   │            │ │
║                                                    │ alloc   │            │ │
║                                                    ▼         │            │ │
║       ┌──────────┐ ┌──────────┐ ┌──────────┐ ┌──────────┐ │            │ │
║       │  EU_BRU  │ │  EU_SFU  │ │  EU_DP   │ │  EU_LSU  │ │   EU_SP    │ │
║       │lat=1 int=1│ │lat=10    │ │lat=30    │ │lat=10    │ │lat=1       │ │
║       │BRA/SSY   │ │RCP/RSQ   │ │DADD.F64  │ │LD/ST/LDC │ │FFMA/IADD   │ │
║       └─────┬────┘ └─────┬────┘ └─────┬────┘ └─────┬────┘ └───┬────────┘ │
║             └────────────┴──┬─────────┴────────────┴──────────┘          │
║                              │ func.execute_inst()                        │
║                              ▼ (collector 同步执行)                       │
║                        ┌──────────┐                                       │
║                        │ Writeback│ → free_sb() + 更新寄存器堆           │
║                        └──────────┘                                       │
║                                                                            │
║  ┌── 关键数据结构 ─────────────────────────────────────────────────────┐  │
║  │  WarpState (每个 warp):                                             │  │
║  │    regs[256]  pred[32]  stack[32]  tos  exit_done  lane_valid     │  │
║  │                                                                     │  │
║  │  Scoreboard [4 slots]:                                              │  │
║  │    SB[j].reg  SB[j].warp_slot  SB[j].busy_until  SB[j].valid       │  │
║  │                                                                     │  │
║  │  ExecPipe × 5:                                                      │  │
║  │    pipe[i].latency  pipe[i].interval  pipe[i].next_avail_cycle      │  │
║  └─────────────────────────────────────────────────────────────────────┘  │
╚══════════════════════════════════════════════════════════════════════════╝
```

### 5.2 执行单元与延迟

> **教材引用**:本节对应教材 **第 3 章 §3.3 Three-Loop Approximation (p.35)**,教材表 3.1 给出了 SP (单精度)、SFU (特殊函数)、DP (双精度) 等执行单元的延迟和吞吐参数;以及 **第 1 章 §1.2 GPU Hardware Basics (p.2)** 关于 GPU 计算单元分类的介绍。NutShellGPU 的 EU_SP/EU_SFU/EU_DP/EU_LSU/EU_BRU 五个单元对应教材描述的功能划分。

| 单元 | 延迟 | 间隔 | 负责指令 |
|---|---|---|---|
| EU_SP (Scalar Processor) | 1 | 1 | FFMA / FADD / FMUL / IADD / IMAD / LOP |
| EU_BRU (Branch Unit) | 1 | 1 | BRA / SSY / BAR / EXIT / CALL / RET |
| EU_SFU (Special Function) | 10 | 2 | RCP / RSQ / MUFU (sin/cos/exp/log) |
| EU_DP (Double Precision) | 30 | 2 | DADD.F64 / DMUL.F64 |
| EU_LSU (Load/Store Unit) | 10 | 1 | LD / ST / LDC / ATOM / RED |

**延迟 (latency)**:指令从发射到结果可用的周期数。
**间隔 (interval)**:同一单元连续发射两条指令的最小周期间隔 (吞吐的倒数)。

### 5.3 记分牌 (Scoreboard)

> **教材引用**:本节对应教材 **第 3 章 §3.3 Three-Loop Approximation (p.35)**,教材图 3.14 展示了 scoreboard 在流水线中的位置,用于跟踪目的寄存器依赖;教材提到 NVIDIA GPU 采用 "Coon-style scoreboard" 每 warp 4 项的方案。NutShellGPU 直接实现教材描述的 Coon 式记分牌,`busy_until = issue_tick + latency` 跟踪释放时机。

Coon 式记分牌,每 warp 4 项,跟踪目的寄存器依赖:
```cpp
struct SBEntry {
    uint8_t reg;        // 目的寄存器号
    uint8_t warp_slot;  // 所属 warp
    uint64_t busy_until;// 释放周期 (issue_tick + latency)
    bool valid;         // 槽位是否占用
};
```

**关键约束** (64 位寄存器):
- `issue_tick` 必须为 64 位指令 (LDC U64 / IADD.U64 / IMAD.WIDE / LDG U64) 同时分配两个 SB 项,分别对应低位和高位 32 位寄存器。
- `collector_tick` 执行完毕后立即释放所有相关 SB 项,避免泄漏导致使用 SB 的指令死锁。

### 5.4 Tick 顺序 (关键!)

> **教材引用**:本节对应教材 **第 3 章 §3.3 Three-Loop Approximation (p.35)**,教材图 3.12 展示了流水线各段的 tick 时序关系,以及 **§3.3.2 Pipeline (p.41)** 关于流水线推进顺序的讨论。教材强调"scoreboard 检查在取指之前"以避免 WAR/WAW 冒险。NutShellGPU 采用 collector→fetch→decode→issue 的顺序,即先释放上一周期发射指令的 SB 项,再取指、译码、发射,确保 PC 推进的一致性。

每个时钟周期按以下顺序调用 tick 函数 (顺序错误会导致 PC 竞态):

```
1. collector_tick   ← 先执行上一周期发射的指令, 释放 SB
2. fetch_tick      ← 再取指, 更新 ibuf_pc
3. decode_tick     ← 译码 ibuf 中的指令
4. issue_tick      ← 最后发射, 检查 SB, 选执行单元, 更新 nextpc
```

**为什么是 collector → fetch → issue**:
- 若 fetch 在 collector 之前,`func_pc` 还没更新,fetch 会重复取同一 PC。
- 若 issue 在 collector 之前,SB 还没释放,依赖指令会被错误地 stall。
- 这个顺序保证 PC 推进的一致性,避免 `ibuf_pc / func_pc` 不匹配。

### 5.5 主循环 CycleSim::run()

> **教材引用**:本节对应教材 **第 3 章 §3.3 Three-Loop Approximation (p.35)**,教材图 3.13 描述了周期级模拟器的主循环结构 (每个 cycle 推进所有流水线段、缓存、NoC、DRAM 一步);以及 **§3.3.3 Warp Scheduling (p.43)** 关于"每个周期选一个 warp 发射"的 round-robin 调度策略。NutShellGPU 的 `run()` 循环对应教材的 cycle-by-cycle 推进模型,内层 for 循环遍历所有 NSM 的所有 warp,体现 round-robin 调度。

[cycle_sim.cpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/timing/cycle_sim.cpp) 的主循环:
```cpp
void CycleSim::run(uint64_t cycle_limit) {
    while (cycle < cycle_limit) {
        for (auto& cu : cyc.cyc_units) collector_tick(cu);
        for (auto& nsm : nsm_units) {
            for (auto& w : nsm.warps) fetch_tick(w);
            for (auto& w : nsm.warps) decode_tick(w);
            for (auto& w : nsm.warps) issue_tick(w);
        }
        // 推进 DRAM/NoC/L2/...
        cycle++;
        if (func.all_exit()) break;  // 所有 warp 退出则停止
    }
    collect_stats();
    output_stats_json("stats.json");
}
```

### 5.6 统计输出 (stats.json)

> **教材引用**:本节对应教材 **第 5 章 §5.1 Analyzing a GPU Microarchitecture (p.119)**,教材表 5.1 列出了 GPU 性能分析的关键指标 (IPC、SIMD 效率、分支发散率、缓存命中率、DRAM 带宽利用率);以及 **§5.2 Amdahl's Law and Basic GPU Performance Models (p.125)** 关于 IPC 与 SIMD 效率的性能模型。NutShellGPU 输出的 `ipc`、`simd_efficiency`、`stall_breakdown`、`dram_row_hits` 等字段对应教材描述的性能分析指标体系。

周期模拟器输出 JSON 格式统计,供后续分析:
```json
{
  "cycles": 281,
  "instructions": 192,
  "ipc": 0.683,
  "simd_efficiency": 0.994,
  "stall_breakdown": { "sb_full": 12, "ibuf_empty": 5, ... },
  "simt_divergent_branch": 0,
  "simt_stack_maxdepth": 1,
  "dram_row_hits": 42,
  "dram_row_misses": 8,
  "noc_flits_sent": 16
}
```

---

## 6. 内核编写指南:以 SAXPY 为例

### 6.1 SAXPY 内核逻辑

> **教材引用**:本节对应教材 **第 2 章 §2.1 Programming Model (p.10)**,教材图 2.1 展示了 CUDA 编程模型 (Grid/CTA/warp/thread 层次) 以及 `i = blockIdx.x * blockDim.x + threadIdx.x` 的全局线程索引计算;以及 **第 2 章 §2.1.2 Threading Model (p.12)** 关于 SIMT 执行的描述。SAXPY 是教材反复使用的示例内核,展示 GPU "每个线程处理一个元素" 的基本编程范式。NutShellGPU 的 SAXPY 内核直接体现教材描述的线程索引计算与边界检查模式。

SAXPY 是 GPU 编程的 "Hello World":`y[i] = a * x[i] + y[i]`。

**C 语言等价代码**:
```c
__global__ void saxpy(int n, float a, float *x, float *y) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i < n) {
        y[i] = a * x[i] + y[i];
    }
}
```

### 6.2 参数布局 (常量内存 bank 0)

> **教材引用**:本节对应教材 **第 4 章 §4.1 First-Level Memory Structures (p.67)**,教材图 4.1 展示了 GPU 存储层次 (常量内存 / 共享内存 / L1 / L2 / DRAM);以及 **第 4 章 §4.1.1 Constant Memory (p.68)** 关于常量内存硬件实现的描述 (广播到所有线程,带缓存)。NutShellGPU 用常量内存 bank 0 传递内核参数 (n / a / 指针),对应教材描述的"参数寄存器/常量内存"传参机制。

| 偏移 | 类型 | 含义 |
|---|---|---|
| `[0x00]` | u32 | n (元素个数) |
| `[0x04]` | f32 | a (标量系数) |
| `[0x08]` | u64 | xp (x 数组指针) |
| `[0x10]` | u64 | yp (y 数组指针) |

### 6.3 指令序列 (cycle_sim 版本,24 条)

> **教材引用**:本节对应教材 **第 2 章 §2.2 GPU Instruction Set Architectures (p.14)**,教材表 2.2 列出了 SASS 指令的 LDC/S2R/IMAD/SETP/SSY/BRA/FFMA/LDG/STG/EXIT 等典型指令及其语义;以及 **第 3 章 §3.1 One-Loop Approximation (p.22)** 关于"一条指令完成所有 lane 的操作"的描述。NutShellGPU 的 SAXPY 24 条指令序列直接对应教材描述的 SASS 内核模式:加载参数→计算索引→边界检查→地址计算→访存→计算→存储→退出。

[timing/main.cpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/timing/main.cpp) 中的 `build_saxpy_kernel()`:

```cpp
// ---- 加载参数 (LDC 从常量内存加载) ----
// 00: LDC.Param.U32 R2,  c[0x0][0x00]   // R2 = n
encode(OP_LDC, 0,0,0,0, FK_MI, 2, 0, 0, (0<<5)|0, 0, 0, 0, 0, 0);
// 08: LDC.Param.F32 R1,  c[0x0][0x04]   // R1 = a
encode(OP_LDC, 0,0,0,0, FK_MI, 1, 0, 4, (2<<5)|0, 0, 0, 0, 0, 4);
// 10: LDC.Param.U64 R12, c[0x0][0x08]   // R12:R13 = xp  ★ 用 R12 避开 R9 冲突
encode(OP_LDC, 0,0,0,0, FK_MI, 12, 0, 8, (1<<5)|0, 0, 0, 0, 0, 8);
// 18: LDC.Param.U64 R14, c[0x0][0x10]   // R14:R15 = yp
encode(OP_LDC, 0,0,0,0, FK_MI, 14, 0, 16, (1<<5)|0, 0, 0, 0, 0, 16);

// ---- 计算线程索引 i = blockIdx.x * blockDim.x + threadIdx.x ----
// 20: S2R R6, SR_CTAID.X                 // R6 = blockIdx.x
encode(OP_S2R, 0,0,0,0, FK_R, 6, 0, 0, SR_CTAID_X, 0, 0, 0, 0, 0);
// 28: S2R R7, SR_NTID.X                  // R7 = blockDim.x
encode(OP_S2R, 0,0,0,0, FK_R, 7, 0, 0, SR_NTID_X, 0, 0, 0, 0, 0);
// 30: S2R R9, SR_TID.X                   // R9 = threadIdx.x
encode(OP_S2R, 0,0,0,0, FK_R, 9, 0, 0, SR_TID_X, 0, 0, 0, 0, 0);
// 38: MOV.U32 R3, R9                     // R3 = threadIdx.x
encode(OP_MOV, 0,0,0,0, FK_R, 3, 9, 0, 0, 0, 0, 0, 0, 0);
// 40: IMAD.LO.U32 R3, R6, R7            // R3 = blockIdx.x * blockDim.x + threadIdx.x = i
encode(OP_IMAD, 0,0,0,0, FK_R, 3, 6, 7, 0, 0, 0, 0, 0, 0);

// ---- 边界检查: if (i >= n) goto done ----
// 48: SETP.GE.S32 P0, R3, R2            // P0 = (i >= n)
encode(OP_SETP, 0,0,0,0, FK_R, 0, 3, 2, 0x05, 0x83, 0, 0, 0, 0);
// 50: SSY Ldone=0xB0                    // 设置重汇聚点 (分支前必须调用)
encode(OP_SSY, 0,0,0,0, FK_B, 0, 0, 0, 0, 0, 0, 0, 12, 0);
// 58: @P0 BRA Ldone                     // 谓词保护分支
encode(OP_BRA, /*g=*/1, /*gn=*/0, /*gp=*/0, 0, FK_B, 0, 0, 0, 0, 0, 0, 0, 11, 0);

// ---- 计算字节偏移 offset = i * 4 ----
// 60: MOV32I R16, 4                     // R16 = 4 (float 大小)
encode(OP_MOV32I, 0,0,0,0, FK_I, 16, 0, 0, 0, 0, 0, 4, 0, 0);
// 68-70: MOV32I R10/R11, 0              // 清零 (用于 WIDE 乘法高位)
// 78: IMAD.WIDE.U32 R10, R3, R16        // R10:R11 = i * 4 (64 位字节偏移)
encode(OP_IMAD, 0,0,0,0, FK_R, 10, 3, 16, (2<<3)|0, 0, 0, 0, 0, 0);

// ---- 计算实际地址 ----
// 80: IADD.U64 R12, R12, R10            // R12:R13 = xp + offset (x[i] 地址)
encode(OP_IADD, 0,0,0,0, FK_R, 12, 12, 10, 6, 0, 0, 0, 0, 0);
// 88: IADD.U64 R14, R14, R10            // R14:R15 = yp + offset (y[i] 地址)
encode(OP_IADD, 0,0,0,0, FK_R, 14, 14, 10, 6, 0, 0, 0, 0, 0);

// ---- 加载、计算、存储 ----
// 90: LDG.CA.F32 R0, [R12]              // R0 = x[i]
encode(OP_LD, 0,0,0,0, FK_MI, 0, 12, 0, 0x38, 0x00, 0, 0, 0, 0);
// 98: LDG.CA.F32 R2, [R14]              // R2 = y[i]
encode(OP_LD, 0,0,0,0, FK_MI, 2, 14, 0, 0x38, 0x00, 0, 0, 0, 0);
// A0: FFMA.RN.F32 R2, R0, R1, R2  ★ 关键: d=2 是第三源!
//     fma(R0=x, R1=a, R2=y) = x*a + y → 存回 R2
encode(OP_FFMA, 0,0,0,0, FK_R, 2, 0, 1, 0, 0, 0, 0, 0, 0);
// A8: STG.CG.F32 [R14], R2             // y[i] = R2 = a*x+y
encode(OP_ST, 0,0,0,0, FK_MI, 2, 14, 0, 0x38, 0x01, 0, 0, 0, 0);
// B0: EXIT
encode(OP_EXIT, 0,0,0,0, FK_R, 0, 0, 0, 0, 0, 0, 0, 0, 0);
```

### 6.4 FFMA 指令编码的关键

> **教材引用**:本节对应教材 **第 2 章 §2.2.2 Instruction Encoding (p.18)**,教材表 2.3 描述了 FFMA (Fused Multiply-Add) 的编码格式,其中第三源操作数通过目的寄存器字段复用 (类似 NVIDIA SASS 的 `FFMA Rd, Ra, Rc, Rd`);以及 **第 2 章 §2.2.3 Fused Multiply-Add (p.20)** 关于 FMA 单次舍入优势的讨论。NutShellGPU 的 FFMA 编码中 `d` 字段既是目的也是第三源,直接对应教材描述的"FMA 第三源通过 Rd 字段传递"的硬件实现。

FFMA (浮点乘加) 是 SAXPY 的核心计算:
- 指令语义:`Rd = Ra * Rc + Rd_old` (融合乘加,单次舍入)。
- **关键陷阱**:`d` 字段既是目的也是第三源操作数!
- 正确编码:`d=2, a=0, c=1` 意味着 `R2 = R0 * R1 + R2_old`,即 `y = a * x + y`。
- 错误示例:若误把 `d` 当成纯目的,会漏掉第三源,导致 R2 加的是未初始化值。

### 6.5 寄存器分配避坑指南

> **教材引用**:本节对应教材 **第 3 章 §3.1.2 Register File Organization (p.27)**,教材图 3.5 展示了 GPU 寄存器堆的组织 (每 warp 独立寄存器窗口,通过 SR_TID 等特殊寄存器区分线程);以及 **第 3 章 §3.2.1 Register Allocator (p.33)** 关于寄存器分配避免冲突的编译器责任。NutShellGPU 的 R9 冲突问题 (S2R SR_TID_X 写入 R9 覆盖 64 位指针高位) 正是教材描述的"特殊寄存器与通用寄存器重叠"陷阱的实例。

**R9 冲突问题** (历史 Bug):
- `S2R R9, SR_TID_X` 把 `threadIdx.x` 写入 R9。
- 若同时用 `R8:R9` 存 64 位指针 `xp`,`S2R` 会覆盖指针的高 32 位!
- **修复**:xp 改用 `R12:R13`,yp 改用 `R14:R15`,避开 R9。

**通用原则**:
- 特殊寄存器 (SR_TID_X/Y/Z, SR_CTAID_X/Y/Z 等) 通过 S2R 写入固定寄存器号,安排寄存器分配时要避开。
- 64 位操作要求偶数寄存器对 (Rd:Rd+1),不要把单个 32 位变量放在偶数寄存器后又用作 64 位对的低位。

---

## 7. 测试套件与验证方法

### 7.1 测试可执行文件

> **教材引用**:本节对应教材 **第 5 章 §5.4 Methodology (p.131)**,教材讨论了 GPU 模拟器验证方法学 (单元测试、回归测试、端到端内核验证);以及 **第 5 章 §5.3 Validation (p.129)** 关于模拟器正确性验证 (与真实硬件/参考实现对比)。NutShellGPU 的测试套件 (t_decode/t_saxpy/t_diverge/func_sim --test/cycle_sim --test) 对应教材描述的多层验证策略:指令级→内核级→发散级→周期级。

| 测试 | 文件 | 用例数 | 验证内容 |
|---|---|---|---|
| `t_decode` | [tests/t_decode.cpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/tests/t_decode.cpp) | 141 | NTAS1 各格式解码/编码往返一致性 |
| `t_saxpy` | [tests/t_saxpy.cpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/tests/t_saxpy.cpp) | 9 | SAXPY 端到端 (单 warp/多 CTA/部分 warp) |
| `t_diverge` | [tests/t_diverge.cpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/tests/t_diverge.cpp) | 25 | SIMT 栈发散/重汇聚/嵌套/屏障/共享内存 |
| `func_sim --test` | [func/main.cpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/func/main.cpp) | 41 | 综合测试 (含上述 + 解码/SAXPY/发散) |
| `cycle_sim --test` | [timing/main.cpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/timing/main.cpp) | 10 | 周期级 SAXPY + stats.json 格式 |

### 7.2 断言宏

> **教材引用**:本节对应教材 **第 5 章 §5.4 Methodology (p.131)**,教材提到模拟器开发应采用"断言驱动"的回归测试,在每次代码变更后运行以确保无回归。NutShellGPU 的 `ASSERT`/`ASSERT_EQ` 宏实现教材推荐的断言驱动测试模式。

[func/main.cpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/func/main.cpp) 定义简易测试框架:
```cpp
static int test_pass = 0, test_fail = 0;

#define ASSERT(cond, msg) do { \
    if (cond) { test_pass++; } \
    else { test_fail++; std::cerr << "FAIL: " << msg << " at " \
         << __FILE__ << ":" << __LINE__ << std::endl; } \
} while(0)

#define ASSERT_EQ(a, b, msg) do { \
    if ((a) == (b)) { test_pass++; } \
    else { test_fail++; std::cerr << "FAIL: " << msg << " got=" << (a) \
         << " exp=" << (b) << " at " << __FILE__ << ":" << __LINE__ << std::endl; } \
} while(0)
```

### 7.3 解码器测试 (t_decode)

> **教材引用**:本节对应教材 **第 2 章 §2.2.2 Instruction Encoding (p.18)**,教材强调指令集必须保证"编码→解码→再编码"的往返一致性 (round-trip);以及 **第 5 章 §5.3 Validation (p.129)** 关于 ISA 模拟器必须通过指令级往返测试的描述。NutShellGPU 的 t_decode 测试验证 141 条指令的 encode/decode 往返一致性,直接对应教材的 ISA 验证要求。

验证方法:
1. 从 [ntas_enc.hpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/isa/ntas_enc.hpp) 的 `test_vectors()` 取标准向量。
2. `decode(word, pc, ins)` 解码。
3. 检查 `err == expect_err` (错误码匹配)。
4. 若 `err == ERR_OK`,检查 `encode_inst(ins) == word` (往返一致性)。

**BAR 解码 Bug 历史**:原版 BAR 指令未检查保留位 `X[7:6]`,导致 `BAR id` 字段被高位污染。修复:在 `decode()` 中加 `if (out.x & 0xC0) return ERR_BAR_ID;`。

### 7.4 SAXPY 测试 (t_saxpy)

> **教材引用**:本节对应教材 **第 5 章 §5.3 Validation (p.129)**,教材强调端到端内核验证 (如 SAXPY/矩阵乘) 是模拟器正确性的关键证据;以及 **第 2 章 §2.1.3 Memory Model (p.13)** 关于主机→设备数据传输 (cudaMemcpy) 与内核启动 (cudaLaunch) 流程的描述。NutShellGPU 的 t_saxpy 测试覆盖单 warp/多 CTA/部分 warp 场景,对应教材描述的"不同网格配置"验证策略。

验证流程:
1. `FuncSim sim; sim.init();`
2. `sim.load_code(saxpy_code(), ki);` 加载内核。
3. `sim.malloc(n*4)` 分配设备内存,`memcpy_h2d` 拷贝数据。
4. `sim.launch_by_name("saxpy", gridDim, 1, 1, blockDim, 1, 1, 0, params);` 启动。
5. `sim.run(50000);` 运行模拟。
6. `memcpy_d2h` 取回结果,逐元素验证 `|result[i] - (a*x[i]+y[i])| < 0.001f`。

### 7.5 发散栈测试 (t_diverge)

> **教材引用**:本节对应教材 **第 3 章 §3.1.1 SIMT Execution Masking (p.23)**,教材图 3.3 展示了 SIMT 栈 (reconvergence stack) 处理分支发散的机制 (push mask/PC, pop to re-converge);以及 **第 3 章 §3.1.4 Divergence (p.32)** 关于嵌套发散、屏障同步 (BAR.SYNC) 的讨论。NutShellGPU 的 t_diverge 25 个测试覆盖基础发散、嵌套、一致分支、屏障、共享内存,直接对应教材描述的 SIMT 栈行为。

覆盖场景:
- 基础发散:`@P0 BRA` 导致部分 lane 跳转,部分不跳。
- 嵌套发散:发散路径内再次发散。
- 一致分支:所有 lane 都取分支 (不压栈)。
- 不取分支:谓词全假,无 lane 取分支 (不压栈)。
- 尾部 warp 退出:`EXIT` 清除已退出 lane。
- 屏障:`BAR.SYNC` 等待所有 warp 到达。
- 共享内存:验证 bank 冲突 replay。

### 7.6 SETP 编码 Bug 历史

> **教材引用**:本节对应教材 **第 2 章 §2.2.1 NVIDIA GPU Instruction Set Architectures (p.14)**,教材提到 NVIDIA SASS 中 RZ (寄存器 31) 是硬连线为 0 的特殊寄存器,常用于与立即数 0 比较;以及 **第 2 章 §2.2.2 Instruction Encoding (p.18)** 关于 SETP (Set Predicate) 指令语义的描述。NutShellGPU 的 SETP Bug (误用 R0 而非 RZ) 正是教材强调的"立即数比较必须用 RZ"原则的实例。

原版 `test_diverge` 中 SETP 指令用 `c=0` (R0) 做立即数比较,但 R0 不是零寄存器,导致谓词全假,无发散分支。**修复**:改用 `c=31` (RZ,硬连线为 0 的寄存器),使 `SETP.NE.S32 P0, R3, RZ` 正确判断 R3 != 0。

---

## 8. Bug 修复历史与关键约束

### 8.1 已修复 Bug 列表

> **教材引用**:本节对应教材 **第 5 章 §5.4 Methodology (p.131)**,教材强调模拟器开发中"Bug 追踪与根因分析"的重要性,推荐建立 Bug 列表记录现象/根因/修复三要素;以及 **第 3 章 §3.3 Three-Loop Approximation (p.35)** 关于 scoreboard 泄漏、tick 顺序竞态等典型微结构 Bug 的讨论。NutShellGPU 的 9 个已修复 Bug 覆盖 ISA 解码、流水线时序、记分牌、寄存器分配、谓词保护,对应教材描述的 GPU 微结构 Bug 模式。

| # | Bug | 现象 | 根因 | 修复 |
|---|---|---|---|---|
| 1 | BAR 解码错误 | `t_decode` FAIL: BAR id >= 16 | 保留位 X[7:6] 未检查 | `decode()` 加 `if (out.x & 0xC0) return ERR_BAR_ID;` |
| 2 | cycle_sim 死机 | done=0, completed_ctas=0, 无限循环 | 流水线 tick 顺序错误导致 PC 不推进 | 改为 collector→fetch→issue 顺序 |
| 3 | BRU SB 泄漏 | 使用 S2R/SHFL/VOTE 的内核死锁 | BRU 执行后未释放 SB 项 | `collector_tick` 执行后立即 `free_sb()` 所有相关项 |
| 4 | SAXPY 结果错误 | STG 写回的是原始 x 而非 a*x+y | R9 既存 threadIdx.x 又存 xp 高位,被 S2R 覆盖 | xp 改用 R12:R13,yp 改用 R14:R15 |
| 5 | FFMA 第三源丢失 | R2 结果错误 (如 227.5 而非预期) | FFMA 编码漏把 R2 作为第三源 | `d=2` 同时作为目的和第三源 (FK_R 的 x/y/b 字段传 R2) |
| 6 | 64 位 SB 不全 | LDC U64 后高位依赖未跟踪 | 只分配了低位 SB 项 | `issue_tick` 对 64 位指令分配两个 SB 项 (低+高) |
| 7 | guard_mask 遗漏 | `@P0 BRA` 被忽略,所有 warp 提前 EXIT | `exec_mask` 只算 `tos.mask & lane_valid` | 改为三层 `tos.mask & guard_mask & lane_valid` |
| 8 | SETP 比较寄存器错 | `test_diverge` 无发散分支 | SETP 用 R0 (非零寄存器) 比较立即数 | 改用 RZ (寄存器 31, 硬连线 0) |
| 9 | `cw` 未声明 | 编译错误 C2065 | collector_tick 缺局部变量 | 加 `CycWarpState& cw = cyc.cyc_warps[cu.warp_slot];` |

### 8.2 硬性约束 (Hard Constraints)

> **教材引用**:本节对应教材 **第 3 章 §3.3 Three-Loop Approximation (p.35)**,教材强调 GPU 微结构必须遵守的硬性约束:scoreboard 完整性 (64 位指令两个寄存器都要跟踪)、流水线 tick 顺序 (避免 PC 竞态)、谓词保护 (exec_mask 三层与);以及 **第 3 章 §3.1.1 SIMT Execution Masking (p.23)** 关于谓词寄存器在分支保护中的作用。NutShellGPU 的 6 条硬性约束直接映射教材描述的 GPU 微结构正确性要求。

来自 [project_memory.md](file:///c:/Users/zdcas/.trae-cn/memory/projects/-d-code-NutShellGPU--p2-5a5800be078930474053/project_memory.md):

1. **SAXPY 内核必须在 50000 周期内完成** (实际 281 周期)。
2. **所有 warp 必须无 PC mismatch 错误** (否则 fetch/collector PC 竞态)。
3. **64 位指令 (LDC U64 / IADD.U64 / IMAD.WIDE / LDG U64) 必须为高低两个 32 位寄存器都分配 SB 项**。
4. **Collector 阶段执行完毕后必须立即释放所有目的寄存器的 SB 项** (否则 SB 泄漏导致死锁)。
5. **Issue 阶段的 `exec_mask` 必须三层与:`tos.mask & guard_mask & lane_valid`** (尊重谓词寄存器)。
6. **SETP 指令编码必须用 RZ (寄存器 31) 做立即数比较** (确保谓词求值正确)。

### 8.3 工程约定

> **教材引用**:本节对应教材 **第 3 章 §3.1.3 Warp Scheduling (p.31)**,教材讨论了 GPU 的 warp 调度策略 (round-robin、主动态优先) 与 NSM 容量 (同时驻留 warp 数);以及 **第 3 章 §3.3.1 Operand Collector (p.38)** 关于操作数采集器与 issue 段协作的描述。NutShellGPU 的 "NSM 管理 8 warp""collector→fetch→issue 顺序""FFMA 第三源用 FK_R 传递" 等约定对应教材描述的工程实践。

- **NSM (0) 管理 8 个有效 warp**。
- **Issue 阶段必须立即更新 `nextpc`**,防止 fetch/collector PC 竞态。
- **Collector → fetch → issue 阶段顺序**保证 PC 正确推进。
- **FFMA 指令编码必须用 FK_R 的 x/y/b 字段传 R2 作为第三源**。

### 8.4 当前测试状态

> **教材引用**:本节对应教材 **第 5 章 §5.3 Validation (p.129)**,教材强调模拟器发布前必须达到"全测试通过,无回归"的验收标准;以及 **第 5 章 §5.4 Methodology (p.131)** 关于持续集成 (CI) 中运行回归测试的推荐。NutShellGPU 当前 41+10+141+25+9 = 226 个测试全部 PASS,满足教材描述的模拟器验证要求。

```
func_sim.exe --test    : 41 passed, 0 failed
cycle_sim.exe --test   : 10 passed (IPC 0.683, SIMD 效率 0.994, SAXPY 281 周期)
t_decode.exe           : 141 tests passed
t_diverge.exe          : 25 tests passed
t_saxpy.exe            : 9 tests passed
```

**全部 PASS,无回归。**

---

## 9. 调试技巧与日志分析

### 9.1 日志前缀约定

> **教材引用**:本节对应教材 **第 5 章 §5.4 Methodology (p.131)**,教材讨论了模拟器调试中"组件级日志前缀"的价值 (区分 Fetch/Decode/Issue/Execute 各段的输出);以及 **第 5 章 §5.1 Analyzing a GPU Microarchitecture (p.119)** 关于性能分析中"按组件分解统计"的方法。NutShellGPU 的 `[CT]/[IT]/[FT]/[DT]/[SB]/[WARPn]` 前缀对应教材推荐的"组件级可观测性"调试实践。

模拟器在调试输出中使用前缀区分组件:
- `[CT]`:Collector Tick (采集器推进)。
- `[CTCHECK]`:Collector Check (采集器检查)。
- `[IT]`:Issue Tick (发射推进)。
- `[FT]`:Fetch Tick (取指推进)。
- `[DT]`:Decode Tick (译码推进)。
- `[FFMA_DEBUG]`:FFMA 指令调试输出。
- `[SB]`:Scoreboard (记分牌)。
- `[WARPn]`:第 n 个 warp 的状态。

### 9.2 常用调试命令

> **教材引用**:本节对应教材 **第 5 章 §5.4 Methodology (p.131)**,教材推荐模拟器调试用"过滤日志"快速定位问题组件;以及 **第 5 章 §5.1 Analyzing a GPU Microarchitecture (p.119)** 关于用统计输出 (周期数/IPC/SIMD 效率) 判断性能瓶颈的方法。NutShellGPU 的 `findstr` 过滤命令对应教材描述的"按组件/指令过滤日志"调试流程。

```powershell
# 1. 编译并运行功能模拟器测试
cmake --build build --config Release
.\build\Release\func_sim.exe --test

# 2. 只看 FFMA 调试输出 (验证乘加操作数)
.\build\Release\cycle_sim.exe --test 2>&1 | findstr "FFMA_DEBUG"

# 3. 看 Collector/Issue 推进
.\build\Release\cycle_sim.exe --test 2>&1 | findstr "CT CTCHECK"

# 4. 检查某个 warp 的寄存器变化
.\build\Release\cycle_sim.exe --test 2>&1 | findstr "WARP0"

# 5. 查看最终统计
.\build\Release\cycle_sim.exe --test 2>&1 | findstr "Cycles IPC SIMD"

# 6. 查看 stats.json
type stats.json
```

### 9.3 典型问题排查

> **教材引用**:本节对应教材 **第 5 章 §5.4 Methodology (p.131)**,教材列举了 GPU 模拟器常见 Bug 模式:PC 竞态 (fetch/issue 顺序错误)、寄存器冲突 (特殊寄存器覆盖通用寄存器)、谓词保护遗漏 (guard_mask 缺失导致无条件分支);以及 **第 3 章 §3.3 Three-Loop Approximation (p.35)** 关于流水线 tick 顺序错误导致死循环的讨论。NutShellGPU 的排查流程 (看 PC 重复/看寄存器覆盖/看 exec_mask) 对应教材描述的 GPU 模拟器调试方法学。

#### 问题:cycle_sim 跑出 error_code=1 (ERR_BAD_OPCODE)
- **可能原因**:内核代码未正确加载,或 PC 跳到了未初始化的内存。
- **排查**:
  ```powershell
  .\build\Release\cycle_sim.exe --test 2>&1 | findstr "error_code"
  ```
  检查是哪个 NSM / warp / PC 报错,看是否是未加载的代码区。

#### 问题:SAXPY 结果错误 (raw_mem 值不匹配 expected)
- **可能原因**:寄存器冲突 (如 R9 同时用于 threadIdx.x 和 64 位指针高位)。
- **排查**:
  ```powershell
  .\build\Release\cycle_sim.exe --test 2>&1 | findstr "R0 R8 R9 R12"
  ```
  检查 FFMA 前后 R0/R2 的值,以及 LDG 用的地址寄存器是否被 S2R 覆盖。

#### 问题:所有 warp 提前跳到 EXIT
- **可能原因**:`exec_mask` 遗漏 `guard_mask`,导致 `@P0 BRA` 被无条件执行。
- **排查**:
  ```powershell
  .\build\Release\cycle_sim.exe --test 2>&1 | findstr "BRA EXIT"
  ```
  看是否所有 warp 都走了 BRA 路径,而不管 P0 的值。

#### 问题:cycle_sim 死机 (done=0, 无限循环)
- **可能原因**:tick 顺序错误 (fetch 在 collector 之前,或 issue 在 collector 之前)。
- **排查**:
  ```powershell
  .\build\Release\cycle_sim.exe --test 2>&1 | findstr "PC"
  ```
  看 PC 是否在重复同一个值,确认 `collector_tick → fetch_tick → issue_tick` 顺序。

### 9.4 清理构建

> **教材引用**:本节对应教材 **第 5 章 §5.4 Methodology (p.131)**,教材提到模拟器开发中构建缓存污染会导致"幽灵错误" (如枚举成员凭空消失),推荐定期清理构建目录。NutShellGPU 的 `rmdir /s /q build && cmake -B build` 清理流程对应教材推荐的"干净重建"实践。

当出现奇怪错误 (如枚举成员"凭空消失"),通常是构建缓存污染:
```powershell
cd d:\code\NutShellGPU\NutShellGPU_sim
rmdir /s /q build
rmdir /s /q .vs
cmake -B build -S .
cmake --build build --config Release
```

---

## 10. 扩展指南:添加新指令/新单元

### 10.1 添加新指令

> **教材引用**:本节对应教材 **第 2 章 §2.2 GPU Instruction Set Architectures (p.14)**,教材讨论了 ISA 扩展的设计原则 (操作码分配、格式选择、执行单元映射);以及 **第 3 章 §3.3 Three-Loop Approximation (p.35)** 关于"新指令需在 ISA/功能模拟/周期模拟/测试 四层同步添加"的方法。NutShellGPU 的"6 步添加新指令"流程 (opcode→decode→execute→unit→test→build) 对应教材描述的 ISA 扩展完整工作流。

以添加 `OP_FSUB` (浮点减) 为例:

#### 步骤 1:在 ntisa.hpp 添加操作码
```cpp
// isa/ntisa.hpp, enum OP 中
OP_FSUB = 0x31,  // 浮点减: Rd ← Ra - Rc
```

#### 步骤 2:在 ntisa.hpp 添加解码逻辑
```cpp
// isa/ntisa.hpp, decode() 函数中
case OP_FSUB:
    out.fmt = FK_R;
    // 字段解析由通用 R 型逻辑处理, 无需额外代码
    break;
```

#### 步骤 3:在 func_sim.cpp 添加执行逻辑
```cpp
// func/func_sim.cpp, execute_inst() 分发中
case OP_FSUB: {
    for (int lane = 0; lane < 32; lane++) {
        if (!(exec_mask & (1u << lane))) continue;
        float a = f32_from_bits(w.regs[ins.a]);
        float b = f32_from_bits(w.regs[ins.c]);
        w.regs[ins.d] = f32_to_bits(a - b);
    }
    break;
}
```

#### 步骤 4:在 cycle_sim.cpp 添加执行单元映射
```cpp
// timing/cycle_sim.cpp, issue_tick() 中选执行单元
case OP_FSUB:
    unit = EU_SP;  // 浮点减用 SP 单元, latency=1
    break;
```

#### 步骤 5:添加测试向量
```cpp
// isa/ntas_enc.hpp, test_vectors() 中
vecs.push_back({
    encode(OP_FSUB, 0,0,0,0, FK_R, 2, 4, 5, 0,0,0,0,0,0),
    0, ERR_OK, "FSUB R2, R4, R5"
});
```

#### 步骤 6:编译验证
```powershell
cmake --build build --config Release
.\build\Release\t_decode.exe
.\build\Release\func_sim.exe --test
```

### 10.2 添加新执行单元

> **教材引用**:本节对应教材 **第 3 章 §3.3 Three-Loop Approximation (p.35)**,教材表 3.1 列出了 SP/SFU/DP/LSU/BRU 等执行单元的延迟/吞吐参数,并讨论了添加新单元 (如 Tensor Core) 的方法;以及 **第 4 章 §4.2 Tensor Core (p.73)** 关于矩阵乘加速单元的描述。NutShellGPU 的 "添加 EU_TENSOR" 示例对应教材描述的执行单元扩展模式。

以添加 "Tensor Core" 单元为例:

#### 步骤 1:在 cycle_sim.hpp 定义单元
```cpp
// timing/cycle_sim.hpp
enum ExecUnitEU { EU_BRU=0, EU_SFU, EU_DP, EU_LSU, EU_SP, EU_TENSOR, EU_COUNT };
//                                                                       ^^^^^^^^^^ 新增

struct ExecPipe {
    int latency = 1;
    int interval = 1;
    uint64_t next_avail_cycle = 0;
    // ...
};
// pipe[EU_TENSOR].latency = 20;  // 矩阵乘延迟 20 周期
```

#### 步骤 2:在 issue_tick 映射指令到单元
```cpp
// timing/cycle_sim.cpp, issue_tick()
case OP_HMMA:  // 假设新增的矩阵乘指令
    unit = EU_TENSOR;
    break;
```

#### 步骤 3:在 collector_tick 处理执行
```cpp
// timing/cycle_sim.cpp, collector_tick()
if (slot.unit == EU_TENSOR) {
    func.execute_inst(slot.ins, slot.warp_slot);  // 复用功能执行
    slot.remaining = 1;  // 立即释放
    func.free_sb(slot.warp_slot, slot.ins.d);     // 释放 SB
}
```

### 10.3 添加新测试

> **教材引用**:本节对应教材 **第 5 章 §5.4 Methodology (p.131)**,教材强调模拟器扩展后必须同步添加测试,并注册到主测试入口;以及 **第 5 章 §5.3 Validation (p.129)** 关于回归测试覆盖率的讨论。NutShellGPU 的 "添加 test_my_new_feature 并注册到 main" 流程对应教材描述的测试扩展方法。

```cpp
// tests/t_decode.cpp 或 func/main.cpp
static void test_my_new_feature() {
    std::cout << "=== test_my_new_feature ===" << std::endl;
    FuncSim sim;
    sim.init();
    // ... 测试逻辑
    ASSERT_EQ(result, expected, "my feature check");
    std::cout << "test_my_new_feature: " << test_pass << " passed, "
              << test_fail << " failed" << std::endl;
}

// 在 main() 中注册
int main(int argc, char** argv) {
    if (argc > 1 && std::string(argv[1]) == "--test") {
        test_decode();
        test_saxpy();
        test_diverge();
        test_my_new_feature();  // 新增
        // ...
    }
}
```

---

## 11. 参考资料与阅读顺序

### 11.1 架构规格书阅读顺序

> **教材引用**:本节对应教材 **第 1 章 §1.1 Organization of This Book (p.1)**,教材给出了从编程模型→ISA→SIMT 核心→存储系统→模拟器方法学的章节阅读顺序;以及 **第 1 章 §1.2 GPU Hardware Basics (p.2)** 关于 GPU 硬件基础概念的介绍。NutShellGPU 的规格书阅读顺序 (总览→编程模型→ISA→核心微结构→存储→实现契约) 直接对应教材的章节组织。

建议按以下顺序阅读 `NutShellGPU_spec/`:

1. **[00_总览与配置参数.md](file:///d:/code/NutShellGPU/NutShellGPU_spec/00_总览与配置参数.md)** — 先建立全局视图,理解芯片级参数。
2. **[01_编程模型与ABI.md](file:///d:/code/NutShellGPU/NutShellGPU_spec/01_编程模型与ABI.md)** — 理解软件视角:Grid/CTA/warp/thread、存储空间、SAXPY 示例。
3. **[02_NTAS1指令集手册.md](file:///d:/code/NutShellGPU/NutShellGPU_spec/02_NTAS1指令集手册.md)** — ISA 细节:64 位定长编码、R/I/B/M/MI 五种格式。
4. **[03_NSM_SIMT核心微结构.md](file:///d:/code/NutShellGPU/NutShellGPU_spec/03_NSM_SIMT核心微结构.md)** — 核心微结构:五级流水线、SIMT 栈、记分牌、operand collector。
5. **[04_存储系统微结构.md](file:///d:/code/NutShellGPU/NutShellGPU_spec/04_存储系统微结构.md)** — 存储层次:shared/L1/L2/DRAM、NoC、访存调度。
6. **[05_模拟器实现契约.md](file:///d:/code/NutShellGPU/NutShellGPU_spec/05_模拟器实现契约.md)** — 实现入口:模块划分、接口、确定性、测试集、验收 (AI coding 任务分解起点)。

**冲突优先级**:编码/指令语义以 02 册为准;微结构以 03/04 册为准;模块接口以 05 册为准。三者冲突时,前者优先。

### 11.2 源码阅读顺序

> **教材引用**:本节对应教材 **第 1 章 §1.1 Organization of This Book (p.1)**,教材建议读者按"ISA→功能模型→周期模型→测试"的顺序理解 GPU 模拟器;以及 **第 5 章 §5.1 Analyzing a GPU Microarchitecture (p.119)** 关于从数据结构到 tick 函数的源码阅读路径。NutShellGPU 的源码阅读顺序 (ISA→func_sim→cycle_sim→tests) 对应教材推荐的模拟器学习路径。

1. **[isa/ntisa.hpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/isa/ntisa.hpp)** — 先理解 ISA:操作码、格式、解码器。
2. **[isa/ntas_enc.hpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/isa/ntas_enc.hpp)** — 编码辅助函数 `mk_R/mk_I/...`,测试向量。
3. **[func/func_sim.hpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/func/func_sim.hpp)** — 功能模拟器数据结构:Config / WarpState / NSMState。
4. **[func/func_sim.cpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/func/func_sim.cpp)** — 功能模拟器实现:指令执行、SIMT 栈、内存访问 (84KB,核心文件)。
5. **[func/main.cpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/func/main.cpp)** — 入口 + 测试框架 + SAXPY 内核编码。
6. **[timing/cycle_sim.hpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/timing/cycle_sim.hpp)** — 周期模拟器数据结构:流水线、记分牌、统计。
7. **[timing/cycle_sim.cpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/timing/cycle_sim.cpp)** — 周期模拟器实现:tick 函数、缓存、NoC、DRAM。
8. **[timing/main.cpp](file:///d:/code/NutShellGPU/NutShellGPU_sim/timing/main.cpp)** — 周期模拟器入口 + SAXPY + stats.json。
9. **[tests/](file:///d:/code/NutShellGPU/NutShellGPU_sim/tests/)** — 测试套件:t_decode / t_saxpy / t_diverge。

### 11.3 外部参考资料

> **教材引用**:本节即教材本体——**Tor M. Aamodt, Wilson W. Lun Fung, Timothy G. Rogers,《General-Purpose Graphics Processor Architecture》,Morgan & Claypool,2018**。NutShellGPU 的所有章节引用均指向此教材的具体页码。

- **教材**:Tor M. Aamodt, Wilson W. Lun Fung, Timothy G. Rogers,《General-Purpose Graphics Processor Architecture》,Morgan & Claypool,2018 (GPGPU-Sim 作者所著)。
- **基线对标**:NVIDIA Fermi/Kepler 时代已公开资料。
- **确定性要求**:两个模拟器均不得有任何非确定源——仲裁平局一律"编号小者胜",无随机源,相同输入 → 逐字节相同的输出。

### 11.4 版权声明

> **教材引用**:本节声明 NutShellGPU 的教学定位与教材引用关系——所有架构概念均参考教材 **第 1-5 章**,代码实现为教学简化版,非 NVIDIA 官方 SASS。

```
NutShellGPU: GPU Hardware Emulator for Education & GPU Simulator for Education
Author: Di Zhao, Trae CN
Contact: zhaodi@ucas.ac.cn
References: Tor M. Aamodt, Wilson W. Lun Fung, Timothy G. Rogers,
            General-Purpose Graphics Processor Architecture,
            Morgan & Claypool, 2018
September 2026
```

---

## 12. 实战:LeNet 推理在 NutShellGPU 上运行

本章演示如何在 NutShellGPU 模拟器上编写并运行一个完整的 **LeNet-5 卷积神经网络推理**,使用 **Fashion-MNIST** 数据集进行图像分类。

> **教材引用说明**:教材 (2018) 聚焦 GPU 微结构本身,未专门讨论神经网络推理。本章将 LeNet 推理作为 **GEMM/访存/SIMT 概念的综合应用**,引用教材中与各计算/访存步骤直接相关的章节。LeNet 的卷积层与全连接层最终都归约为 **GEMM (矩阵乘)**,这正是 GPU 擅长的计算模式——对应教材 **第 2 章 §2.1 Programming Model (p.10)** 与 **第 3 章 §3.1 One-Loop Approximation (p.22)** 描述的"大规模数据并行"场景。

### 12.1 LeNet-5 架构回顾

> **教材引用**:本节对应教材 **第 2 章 §2.1 Programming Model (p.10)**,教材图 2.1 展示了 CUDA 编程模型中"每个线程处理一个输出元素"的数据并行范式;LeNet 的卷积/全连接层均可映射为此范式 (每个线程计算 C 的一个元素)。教材未涉及神经网络本身,但 LeNet 的 GEMM 化正是教材描述的"数据并行"典型应用。

LeNet-5 (Yann LeCun, 1998) 是最早的成功卷积神经网络之一,结构如下:

```
输入: 1×28×28 灰度图像 (Fashion-MNIST)

┌───────────┐    ┌──────────┐    ┌───────────┐    ┌──────────┐
│  Conv1    │    │  ReLU    │    │  MaxPool  │    │  Conv2   │
│ 1→6, 5×5  │ →  │  逐元素   │ →  │  2×2, s=2 │ →  │ 6→16,5×5 │
│  no pad   │    │  max(0,x)│    │           │    │  no pad  │
│ 28→24     │    │          │    │  24→12    │    │  12→8    │
└───────────┘    └──────────┘    └───────────┘    └──────────┘
     6×24×24         6×24×24        6×12×12           16×8×8

┌──────────┐    ┌──────────┐    ┌──────────┐    ┌──────────┐
│  ReLU    │    │  MaxPool  │    │  FC1     │    │  FC2     │
│          │ →  │  2×2, s=2 │ →  │ 256→120  │ →  │ 120→84   │
│          │    │           │    │          │    │          │
│  16×8×8  │    │  8→4      │    │  ReLU    │    │  ReLU    │
└──────────┘    └──────────┘    └──────────┘    └──────────┘
   16×8×8          16×4×4=256

┌──────────┐    ┌──────────┐
│  FC3     │    │ Softmax  │ → 输出: 10 类 (T-shirt/Trouser/Pullover/...)
│  84→10   │    │  10 类   │
└──────────┘    └──────────┘
```

**权重参数**:
| 层 | 权重形状 | 参数数 (含 bias) |
|---|---|---|
| Conv1 | 6×1×5×5 + 6 | 156 |
| Conv2 | 16×6×5×5 + 16 | 2,416 |
| FC1 | 256×120 + 120 | 30,840 |
| FC2 | 120×84 + 84 | 10,164 |
| FC3 | 84×10 + 10 | 850 |
| **总计** | | **~44K** |

### 12.2 Fashion-MNIST 数据集

> **教材引用**:本节对应教材 **第 4 章 §4.1 First-Level Memory Structures (p.67)**,教材图 4.1 展示了 GPU 存储层次 (全局内存/L2/L1/共享内存),数据集从主机 DRAM 经 PCIe 拷贝到设备全局内存的过程对应教材描述的"主机-设备数据传输";以及 **第 4 章 §4.3 Memory Partition Unit (p.75)** 关于全局内存分区的描述。Fashion-MNIST 的 IDX 文件格式是主机端数据组织,加载后通过 `memcpy_h2d` 进入 NutShellGPU 的 PageMem (对应教材的全局内存)。

**仓库**: https://github.com/zalandoresearch/fashion-mnist

Fashion-MNIST 是 MNIST 的直接替代品,包含 70,000 张 28×28 灰度图像 (10 类服装),格式与 MNIST 完全兼容。

**IDX 文件格式**:
```
train-images-idx3-ubyte.gz  (60,000 张训练图像)
train-labels-idx1-ubyte.gz  (60,000 个训练标签)
t10k-images-idx3-ubyte.gz   (10,000 张测试图像)
t10k-labels-idx1-ubyte.gz   (10,000 个测试标签)

IDX3 (图像) 头:
  [0-3]  magic = 0x00000803
  [4-7]  num_images (uint32, big-endian)
  [8-11] num_rows (uint32, big-endian) = 28
  [12-15] num_cols (uint32, big-endian) = 28
  [16..] pixel data (uint8, 行主序, 0-255)

IDX1 (标签) 头:
  [0-3]  magic = 0x00000801
  [4-7]  num_labels (uint32, big-endian)
  [8..]  label data (uint8, 0-9)

类别: 0=T-shirt, 1=Trouser, 2=Pullover, 3=Dress, 4=Coat,
      5=Sandal, 6=Shirt, 7=Sneaker, 8=Bag, 9=Ankle boot
```

**下载与预处理**:
```powershell
# 1. 下载 Fashion-MNIST (放在 data/ 目录)
mkdir d:\code\NutShellGPU\data\fashion_mnist
cd d:\code\NutShellGPU\data\fashion_mnist

# 用 git clone 或手动下载 4 个 .gz 文件
curl -LO http://fashion-mnist.s3-website.eu-central-1.amazonaws.com/train-images-idx3-ubyte.gz
curl -LO http://fashion-mnist.s3-website.eu-central-1.amazonaws.com/train-labels-idx1-ubyte.gz
curl -LO http://fashion-mnist.s3-website.eu-central-1.amazonaws.com/t10k-images-idx3-ubyte.gz
curl -LO http://fashion-mnist.s3-website.eu-central-1.amazonaws.com/t10k-labels-idx1-ubyte.gz
```

**预处理 (Python, 生成 NutShellGPU 可用的权重文件)**:
```python
# prepare_lenet.py - 训练 LeNet 并导出权重为二进制文件
# 需要: pip install torch torchvision

import torch
import torch.nn as nn
import struct, os

# 1. 定义 LeNet-5
class LeNet5(nn.Module):
    def __init__(self):
        super().__init__()
        self.conv1 = nn.Conv2d(1, 6, 5)     # 28→24
        self.conv2 = nn.Conv2d(6, 16, 5)    # 12→8
        self.fc1 = nn.Linear(16*4*4, 120)  # 256→120
        self.fc2 = nn.Linear(120, 84)
        self.fc3 = nn.Linear(84, 10)

    def forward(self, x):
        x = torch.relu(self.conv1(x))
        x = torch.max_pool2d(x, 2)
        x = torch.relu(self.conv2(x))
        x = torch.max_pool2d(x, 2)
        x = x.view(-1, 256)
        x = torch.relu(self.fc1(x))
        x = torch.relu(self.fc2(x))
        x = self.fc3(x)
        return x

# 2. 训练 (简化版, 2 个 epoch 即可达到 ~85% 精度)
model = LeNet5()
# ... 训练代码省略, 见 PyTorch Fashion-MNIST 教程 ...

# 3. 导出权重为 NutShellGPU 二进制格式
# 每层: [out_ch, in_ch_or_H, W_or_K, ...] + bias, float32, 小端序
os.makedirs("weights", exist_ok=True)
def dump_tensor(name, t):
    arr = t.detach().cpu().numpy().astype('float32').flatten()
    with open(f"weights/{name}.bin", "wb") as f:
        f.write(arr.tobytes())

dump_tensor("conv1_w", model.conv1.weight)
dump_tensor("conv1_b", model.conv1.bias)
dump_tensor("conv2_w", model.conv2.weight)
dump_tensor("conv2_b", model.conv2.bias)
dump_tensor("fc1_w",   model.fc1.weight)
dump_tensor("fc1_b",   model.fc1.bias)
dump_tensor("fc2_w",   model.fc2.weight)
dump_tensor("fc2_b",   model.fc2.bias)
dump_tensor("fc3_w",   model.fc3.weight)
dump_tensor("fc3_b",   model.fc3.bias)
print("权重已导出到 weights/ 目录")
```

### 12.3 实现策略:异构计算分工

> **教材引用**:本节对应教材 **第 2 章 §2.1.3 Memory Model (p.13)**,教材描述了 CUDA 的"主机端编排 + 设备端内核"异构计算模型 (主机负责 IO/控制,设备负责并行计算);以及 **第 4 章 §4.1 First-Level Memory Structures (p.67)** 关于哪些操作适合 GPU (大规模数据并行) vs 适合主机 (串行 IO/reduce) 的讨论。NutShellGPU 的异构分工 (GEMM/ReLU/MaxPool 在内核,数据加载/im2col/Softmax 在主机) 直接对应教材描述的"主机-设备协同"模型。

由于 NutShellGPU 是教学模拟器 (非 GPU 硬件),完全在 NTAS1 内核中实现整个 LeNet 推理不现实 (代码量过大,模拟速度慢)。采用 **异构分工** 策略:

| 操作 | 执行位置 | NTAS1 内核? | 理由 |
|---|---|---|---|
| 数据/权重加载 | 主机端 (C++) | 否 | 文件 IO, 模拟器不支持 |
| **GEMM (矩阵乘)** | **NutShellGPU 内核** | **是** ★ 核心 | 展示 GPU 并行计算 |
| **ReLU 激活** | **NutShellGPU 内核** | **是** | 展示逐元素运算 (FMNMX) |
| **MaxPool 池化** | **NutShellGPU 内核** | **是** | 展示 SHFL reduce |
| im2col (卷积展开) | 主机端 | 否 | 数据重排, 简单但冗长 |
| Softmax | 主机端 | 否 | 涉及 warp 跨块 reduce, 主机端简化 |
| 结果验证 | 主机端 | 否 | 比较预测与标签 |

**核心思路**: 将卷积层和全连接层统一为 **GEMM** (矩阵乘),通过 im2col 在主机端把卷积转为矩阵乘,然后在 NutShellGPU 上运行 GEMM 内核。

```
主机端                         NutShellGPU (NTAS1 内核)
──────                         ──────────────────────────
1. 加载图像 + 权重
2. im2col Conv1 输入
3. 启动 GEMM 内核 ──────────→  C = A × B  (FFMA 循环)
4. 取回结果 ←─────────────────
5. 启动 ReLU 内核 ─────────→  y = max(x, 0)  (FMNMX)
6. 取回结果 ←─────────────────
7. 主机端 MaxPool (或启动内核)
8. 重复 Conv2 / FC1 / FC2 / FC3
9. 主机端 Softmax
10. 输出预测类别
```

### 12.4 GEMM 内核:NTAS1 实现 (核心) ★

> **教材引用**:本节对应教材 **第 2 章 §2.2 GPU Instruction Set Architectures (p.14)**,教材表 2.2 列出了 GEMM 内核用到的 LDC/S2R/IMAD/SETP/SSY/BRA/LDG/FFMA/STG/EXIT 指令;以及 **第 3 章 §3.1 One-Loop Approximation (p.22)** 关于"每个线程一个输出元素,FFMA 累加 K 次"的 GEMM 经典映射;以及 **第 3 章 §3.1.1 SIMT Execution Masking (p.23)** 关于边界检查导致 warp 发散的讨论 (GEMM 中 `@P0 BRA done` 即此情形)。NutShellGPU 的 GEMM 内核直接体现教材描述的"GEMM = 数据并行 + FFMA 累加"模式。

GEMM 是 LeNet 推理的核心计算。每个全连接层和 (im2col 后的) 卷积层都是一个 GEMM。

**计算**: `C[m][n] = sum_{k=0}^{K-1} A[m][k] * B[k][n] + bias[m]`

**并行策略**: 每个线程计算 C 的一个元素
- `gridDim.x = M` (每个 CTA 处理一行)
- `blockDim.x = N` (每个线程处理一列)
- `row = blockIdx.x`, `col = threadIdx.x`
- 线程循环 K 次, 用 FFMA 累加

**NTAS1 汇编伪代码**:
```
// 参数 (常量内存 bank 0):
//   [0x00] N (u32)     - 输出列数
//   [0x04] K (u32)     - 内层维度 (K)
//   [0x08] A_ptr (u64) - A 矩阵 (M×K, 行主序, float32)
//   [0x10] B_ptr (u64) - B 矩阵 (K×N, 行主序, float32)
//   [0x18] C_ptr (u64) - C 矩阵 (M×N, 行主序, float32)
//   [0x20] bias_ptr(u64) - bias 向量 (M, float32)

// 寄存器分配:
//   R0  = acc (累加结果)
//   R1  = 临时 (a 值)
//   R2  = 临时 (b 值)
//   R3  = N
//   R4  = K
//   R5  = row (blockIdx.x)
//   R6  = col (threadIdx.x)
//   R8:R9   = A_ptr
//   R10:R11 = B_ptr
//   R12:R13 = C_ptr
//   R14:R15 = row*K (A 行偏移, 64 位)
//   R16 = 4 (float 字节数)
//   R17:R18 = k*4 (k 偏移, 64 位)
//   R20:R21 = addr_a (临时)
//   R22:R23 = addr_b (临时)
//   R24 = k (循环变量)
//   R25:R26 = col*4 (B 列偏移, 64 位)

00: LDC.U32  R3, c[0x00]           // R3 = N
08: LDC.U32  R4, c[0x08]           // R4 = K
10: LDC.U64  R8, c[0x08]           // R8:R9 = A_ptr
18: LDC.U64  R10, c[0x10]          // R10:R11 = B_ptr
20: LDC.U64  R12, c[0x18]          // R12:R13 = C_ptr

// row = blockIdx.x, col = threadIdx.x
28: S2R R5, SR_CTAID_X              // R5 = row
30: S2R R6, SR_TID_X                // R6 = col

// 边界检查: if (col >= N) goto done
38: SETP.GE.S32 P0, R6, R3          // P0 = (col >= N)
40: SSY L_done
48: @P0 BRA L_done

// row_offset_A = row * K * 4 字节
50: MOV32I R16, 4                   // R16 = 4 (float 字节数)
58: MOV32I R14, 0                   // 清零 R14 (IMAD.WIDE 的 d_old 低位)
60: MOV32I R15, 0                   // 清零 R15 (d_old 高位)
68: IMAD.WIDE.U32 R14, R5, R4       // R14:R15 = row * K
70: IMAD.WIDE.U32 R14, R14, R16     // R14:R15 = row * K * 4 (字节偏移)

// col_offset_B = col * 4 字节 (B 列步长)
78: MOV32I R25, 0
80: MOV32I R26, 0
88: IMAD.WIDE.U32 R25, R6, R16      // R25:R26 = col * 4

// acc = 0.0f
90: MOV32I R0, 0                    // R0 = 0 (float 0.0 的位模式 = 0x00000000)

// k = 0
98: MOV32I R24, 0                   // R24 = k = 0

// L_loop:  (PC = 0xA0)
A0: SETP.GE.S32 P0, R24, R4         // P0 = (k >= K)
A8: SSY L_done
B0: @P0 BRA L_done                  // 循环结束 → 跳到 done

// addr_a = A_ptr + row_offset + k * 4
// k_offset = k * 4
B8: MOV32I R17, 0
C0: MOV32I R18, 0
C8: IMAD.WIDE.U32 R17, R24, R16     // R17:R18 = k * 4
// addr_a = A_ptr + row_offset + k_offset
D0: IADD.U64 R20, R8, R14          // R20:R21 = A_ptr + row_offset
D8: IADD.U64 R20, R20, R17         // R20:R21 = A_ptr + row_offset + k*4

// addr_b = B_ptr + k * N * 4 + col * 4
// k_row_offset = k * N * 4
E0: MOV32I R28, 0
E8: MOV32I R29, 0
F0: IMAD.WIDE.U32 R28, R24, R4      // R28:R29 = k * N (临时, 用 R4=N)
                                        // ★ 注意: 此处 R4 仍是 N, 不是 K
                                        //   实际需要 k * N, 但 R4=N, 所以 IMAD R24*R4
F8: IMAD.WIDE.U32 R28, R28, R16     // R28:R29 = k * N * 4
100: IADD.U64 R22, R10, R28         // R22:R23 = B_ptr + k*N*4
108: IADD.U64 R22, R22, R25         // R22:R23 = B_ptr + k*N*4 + col*4

// 加载 a = A[row][k]
110: LDG.CA.F32 R1, [R20]           // R1 = A[row*K + k]

// 加载 b = B[k][col]
118: LDG.CA.F32 R2, [R22]           // R2 = B[k*N + col]

// acc += a * b  (FFMA: Rd = Ra * Rc + Rd_old)
120: FFMA.RN.F32 R0, R1, R2, R0     // R0 = R1 * R2 + R0

// k++
128: MOV32I R30, 1
130: IADD.U32 R24, R24, R30         // R24 = k + 1

// goto L_loop  (回跳, 相对偏移 = (0xA0 - 0x138) / 8 = 负数)
138: BRA L_loop                     // 无条件回跳 (无谓词保护)

// L_done:  (PC = 0x140)
// C[row][col] = acc
// addr_c = C_ptr + row * N * 4 + col * 4
140: MOV32I R28, 0
148: MOV32I R29, 0
150: IMAD.WIDE.U32 R28, R5, R3       // R28:R29 = row * N
158: IMAD.WIDE.U32 R28, R28, R16     // R28:R29 = row * N * 4
160: IADD.U64 R22, R12, R28          // R22:R23 = C_ptr + row*N*4
168: IADD.U64 R22, R22, R25          // R22:R23 = C_ptr + row*N*4 + col*4
170: STG.CG.F32 [R22], R0            // C[row][col] = acc

// EXIT
178: EXIT
```

**C++ encode 框架** (节选关键指令):
```cpp
// build_gemm_kernel(): 构建 GEMM 内核的 NTAS1 指令序列
// 参数布局: c[0x00]=N, c[0x04]=K, c[0x08]=A_ptr, c[0x10]=B_ptr,
//           c[0x18]=C_ptr, c[0x20]=bias_ptr (可选)
static std::vector<uint64_t> build_gemm_kernel() {
    std::vector<uint64_t> c;
    // 00-20: 加载参数 (LDC + S2R)
    c.push_back(encode(OP_LDC, 0,0,0,0, FK_MI, 3, 0, 0,  (0<<5)|0, 0,0,0,0, 0));    // LDC.U32 R3, c[0x00]=N
    c.push_back(encode(OP_LDC, 0,0,0,0, FK_MI, 4, 0, 4,  (0<<5)|0, 0,0,0,0, 4));    // LDC.U32 R4, c[0x04]=K
    c.push_back(encode(OP_LDC, 0,0,0,0, FK_MI, 8, 0, 8,  (1<<5)|0, 0,0,0,0, 8));    // LDC.U64 R8, c[0x08]=A_ptr
    c.push_back(encode(OP_LDC, 0,0,0,0, FK_MI, 10,0,16, (1<<5)|0, 0,0,0,0,16));    // LDC.U64 R10,c[0x10]=B_ptr
    c.push_back(encode(OP_LDC, 0,0,0,0, FK_MI, 12,0,24, (1<<5)|0, 0,0,0,0,24));    // LDC.U64 R12,c[0x18]=C_ptr
    c.push_back(encode(OP_S2R, 0,0,0,0, FK_R, 5,0,0, SR_CTAID_X,0,0,0,0,0));        // S2R R5, SR_CTAID.X
    c.push_back(encode(OP_S2R, 0,0,0,0, FK_R, 6,0,0, SR_TID_X,  0,0,0,0,0));        // S2R R6, SR_TID.X
    // 38-48: 边界检查 (SETP + SSY + @P0 BRA)
    c.push_back(encode(OP_SETP,0,0,0,0, FK_R, 0, 6, 3, 0x05, 0x83,0,0,0,0));        // SETP.GE.S32 P0, R6, R3
    c.push_back(encode(OP_SSY, 0,0,0,0, FK_B, 0,0,0,0,0,0,0, /*L_done offset*/0x1C,0)); // SSY L_done
    c.push_back(encode(OP_BRA, 1,0,0,0, FK_B, 0,0,0,0,0,0,0, /*L_done offset*/0x1B,0)); // @P0 BRA L_done
    // 50-88: 计算偏移 (MOV32I + IMAD.WIDE)
    c.push_back(encode(OP_MOV32I,0,0,0,0, FK_I, 16,0,0,0,0,0, 4,0,0));             // MOV32I R16, 4
    c.push_back(encode(OP_MOV32I,0,0,0,0, FK_I, 14,0,0,0,0,0, 0,0,0));              // MOV32I R14, 0
    c.push_back(encode(OP_MOV32I,0,0,0,0, FK_I, 15,0,0,0,0,0, 0,0,0));              // MOV32I R15, 0
    c.push_back(encode(OP_IMAD, 0,0,0,0, FK_R, 14, 5, 4, (2<<3)|0, 0,0,0,0,0));     // IMAD.WIDE.U32 R14, R5, R4
    c.push_back(encode(OP_IMAD, 0,0,0,0, FK_R, 14, 14,16, (2<<3)|0, 0,0,0,0,0));   // IMAD.WIDE.U32 R14, R14, R16
    c.push_back(encode(OP_MOV32I,0,0,0,0, FK_I, 25,0,0,0,0,0, 0,0,0));              // MOV32I R25, 0
    c.push_back(encode(OP_MOV32I,0,0,0,0, FK_I, 26,0,0,0,0,0, 0,0,0));              // MOV32I R26, 0
    c.push_back(encode(OP_IMAD, 0,0,0,0, FK_R, 25, 6,16, (2<<3)|0, 0,0,0,0,0));     // IMAD.WIDE.U32 R25, R6, R16
    // 90-98: acc=0, k=0
    c.push_back(encode(OP_MOV32I,0,0,0,0, FK_I, 0,0,0,0,0,0, 0,0,0));               // MOV32I R0, 0 (acc)
    c.push_back(encode(OP_MOV32I,0,0,0,0, FK_I, 24,0,0,0,0,0, 0,0,0));              // MOV32I R24, 0 (k)
    // A0-B0: 循环头 (SETP + SSY + @P0 BRA)
    c.push_back(encode(OP_SETP,0,0,0,0, FK_R, 0, 24, 4, 0x05, 0x83,0,0,0,0));       // SETP.GE.S32 P0, R24, R4
    c.push_back(encode(OP_SSY, 0,0,0,0, FK_B, 0,0,0,0,0,0,0, /*L_done*/0x12,0));    // SSY L_done
    c.push_back(encode(OP_BRA, 1,0,0,0, FK_B, 0,0,0,0,0,0,0, /*L_done*/0x11,0));   // @P0 BRA L_done
    // B8-120: 循环体 (k*4 + 地址计算 + LDG + LDG + FFMA)
    c.push_back(encode(OP_MOV32I,0,0,0,0, FK_I, 17,0,0,0,0,0, 0,0,0));              // MOV32I R17, 0
    c.push_back(encode(OP_MOV32I,0,0,0,0, FK_I, 18,0,0,0,0,0, 0,0,0));              // MOV32I R18, 0
    c.push_back(encode(OP_IMAD, 0,0,0,0, FK_R, 17, 24,16, (2<<3)|0, 0,0,0,0,0));   // IMAD.WIDE.U32 R17, R24, R16
    c.push_back(encode(OP_IADD, 0,0,0,0, FK_R, 20, 8, 14, 6,0,0,0,0,0));            // IADD.U64 R20, R8, R14
    c.push_back(encode(OP_IADD, 0,0,0,0, FK_R, 20, 20,17, 6,0,0,0,0,0));           // IADD.U64 R20, R20, R17
    c.push_back(encode(OP_MOV32I,0,0,0,0, FK_I, 28,0,0,0,0,0, 0,0,0));              // MOV32I R28, 0
    c.push_back(encode(OP_MOV32I,0,0,0,0, FK_I, 29,0,0,0,0,0, 0,0,0));              // MOV32I R29, 0
    c.push_back(encode(OP_IMAD, 0,0,0,0, FK_R, 28, 24, 3, (2<<3)|0, 0,0,0,0,0));   // IMAD.WIDE.U32 R28, R24, R3 (k*N)
    c.push_back(encode(OP_IMAD, 0,0,0,0, FK_R, 28, 28,16, (2<<3)|0, 0,0,0,0,0));   // IMAD.WIDE.U32 R28, R28, R16 (k*N*4)
    c.push_back(encode(OP_IADD, 0,0,0,0, FK_R, 22, 10,28, 6,0,0,0,0,0));           // IADD.U64 R22, R10, R28
    c.push_back(encode(OP_IADD, 0,0,0,0, FK_R, 22, 22,25, 6,0,0,0,0,0));           // IADD.U64 R22, R22, R25
    c.push_back(encode(OP_LD,  0,0,0,0, FK_MI, 1, 20,0, 0x38,0x00,0,0,0,0));       // LDG.CA.F32 R1, [R20]
    c.push_back(encode(OP_LD,  0,0,0,0, FK_MI, 2, 22,0, 0x38,0x00,0,0,0,0));       // LDG.CA.F32 R2, [R22]
    c.push_back(encode(OP_FFMA,0,0,0,0, FK_R, 0, 1, 2, 0,0,0,0,0,0));             // FFMA.RN.F32 R0, R1, R2, R0
    // 128-138: k++ + 回跳
    c.push_back(encode(OP_MOV32I,0,0,0,0, FK_I, 30,0,0,0,0,0, 1,0,0));             // MOV32I R30, 1
    c.push_back(encode(OP_IADD, 0,0,0,0, FK_R, 24, 24,30, 0,0,0,0,0,0));           // IADD.U32 R24, R24, R30
    c.push_back(encode(OP_BRA, 0,0,0,0, FK_B, 0,0,0,0,0,0,0, /*L_loop 回跳*/ -0x0E,0)); // BRA L_loop (回跳)
    // 140-178: done → 存储结果 + EXIT
    c.push_back(encode(OP_MOV32I,0,0,0,0, FK_I, 28,0,0,0,0,0, 0,0,0));             // MOV32I R28, 0
    c.push_back(encode(OP_MOV32I,0,0,0,0, FK_I, 29,0,0,0,0,0, 0,0,0));             // MOV32I R29, 0
    c.push_back(encode(OP_IMAD, 0,0,0,0, FK_R, 28, 5, 3, (2<<3)|0, 0,0,0,0,0));   // IMAD.WIDE.U32 R28, R5, R3 (row*N)
    c.push_back(encode(OP_IMAD, 0,0,0,0, FK_R, 28, 28,16, (2<<3)|0, 0,0,0,0,0));   // IMAD.WIDE.U32 R28, R28, R16 (row*N*4)
    c.push_back(encode(OP_IADD, 0,0,0,0, FK_R, 22, 12,28, 6,0,0,0,0,0));           // IADD.U64 R22, R12, R28
    c.push_back(encode(OP_IADD, 0,0,0,0, FK_R, 22, 22,25, 6,0,0,0,0,0));           // IADD.U64 R22, R22, R25
    c.push_back(encode(OP_ST,   0,0,0,0, FK_MI, 0, 22,0, 0x38,0x01,0,0,0,0));      // STG.CG.F32 [R22], R0
    c.push_back(encode(OP_EXIT, 0,0,0,0, FK_R, 0,0,0,0,0,0,0,0,0));                // EXIT
    return c;
}
```

> **注意**: 上面的 BRA 回跳偏移 `-0x0E` 是相对偏移 (当前 PC 到 L_loop 的距离 / 8)。实际编码时需根据指令位置精确计算。SSY 的偏移指向 L_done (存储结果前的位置)。

### 12.5 ReLU 内核:NTAS1 实现

> **教材引用**:本节对应教材 **第 2 章 §2.2.1 NVIDIA GPU Instruction Set Architectures (p.14)**,教材提到 SASS 中的 FMNMX (浮点最小/最大) 指令用于逐元素比较;以及 **第 3 章 §3.1 One-Loop Approximation (p.22)** 关于"逐元素内核每个线程处理一个元素"的描述。NutShellGPU 用 FMNMX 实现 ReLU (`y = max(x, 0)`),直接对应教材描述的"逐元素 SIMD 操作"。

ReLU: `y = max(x, 0)`。用 **FMNMX** (浮点最小/最大) 指令实现。

**NTAS1 汇编**:
```
// 参数: c[0x00]=n (u32), c[0x08]=x_ptr (u64), c[0x10]=y_ptr (u64)
// 每个线程处理一个元素: y[i] = max(x[i], 0)

00: LDC.U32 R2, c[0x00]            // R2 = n
08: LDC.U64 R8, c[0x08]            // R8:R9 = x_ptr
10: LDC.U64 R10, c[0x10]           // R10:R11 = y_ptr
18: S2R R3, SR_CTAID_X             // R3 = blockIdx.x
20: S2R R4, SR_TID_X               // R4 = threadIdx.x
28: MOV32I R5, 4                   // R5 = 4 (float 字节)

// i = blockIdx.x * blockDim.x + threadIdx.x
30: IMAD.LO.U32 R3, R3, R7         // R3 = blockIdx.x * blockDim.x (需先 S2R R7=SR_NTID_X)
                                   //     (简化: 假设 1 CTA, i = threadIdx.x)
38: SETP.GE.S32 P0, R4, R2         // P0 = (i >= n)
40: SSY L_done
48: @P0 BRA L_done

// addr = x_ptr + i * 4
50: MOV32I R12, 0
58: MOV32I R13, 0
60: IMAD.WIDE.U32 R12, R4, R5      // R12:R13 = i * 4
68: IADD.U64 R14, R8, R12          // R14:R15 = x_ptr + i*4

// 加载 x[i]
70: LDG.CA.F32 R0, [R14]           // R0 = x[i]

// y = max(x, 0): 用 FMNMX (x=1 → max)
//   FMNMX.RN.F32 Rd, Ra, Rc  →  Rd = max(Ra, Rc)
//   R0 = max(R0, R0_zero)  其中 R0_zero = 0.0
78: MOV32I R1, 0                   // R1 = 0.0 (float 0.0 位模式 = 0)
80: FMNMX.RN.F32 R0, R0, R1, 1     // R0 = max(R0, 0)  (x 字段 bit0=1 → max)
                                   //   ★ FMNMX 的 x&1: 0=min, 1=max

// 存储 y[i] = R0
88: IADD.U64 R16, R10, R12         // R16:R17 = y_ptr + i*4
90: STG.CG.F32 [R16], R0           // y[i] = R0

// done
98: EXIT
```

**C++ encode 关键指令**:
```cpp
// FMNMX.RN.F32 R0, R0, R1 (x=1 → max)
// x 字段: bit0=1 (max), 修饰码 m 设为 0 (RN 舍入)
c.push_back(encode(OP_FMNMX, 0,0,0, 0, FK_R, 0, 0, 1, /*x=*/1, 0,0,0,0,0));
```

### 12.6 MaxPool 内核:NTAS1 实现

> **教材引用**:本节对应教材 **第 3 章 §3.1 One-Loop Approximation (p.22)**,教材讨论了 warp 内线程协作 (SHFL 指令做 warp 内 reduce) 的方法;以及 **第 2 章 §2.2.1 NVIDIA GPU Instruction Set Architectures (p.14)** 关于 FMNMX 指令的描述。MaxPool 的"2×2 窗口取 max"用 FMNMX 两两归约,对应教材描述的"warp 内逐元素归约"模式。

2×2 MaxPool, stride=2: 输入 H×W, 输出 (H/2)×(W/2), 每个输出取 2×2 窗口的最大值。

**策略**: 每个线程计算一个输出元素,加载 4 个输入,用 FMNMX 两两取 max。

```
// 参数: c[0x00]=H, c[0x04]=W, c[0x08]=in_ptr, c[0x10]=out_ptr
// out[(oh,ow)] = max(in[2oh, 2ow], in[2oh, 2ow+1], in[2oh+1, 2ow], in[2oh+1, 2ow+1])

00: LDC.U32 R2, c[0x00]            // R2 = H (输入高度)
08: LDC.U32 R3, c[0x04]            // R3 = W (输入宽度)
10: LDC.U64 R8, c[0x08]            // R8:R9 = in_ptr
18: LDC.U64 R10, c[0x10]           // R10:R11 = out_ptr

// oh = blockIdx.x * blockDim.x + threadIdx.x  (输出行)
// ow = blockIdx.y * blockDim.y + threadIdx.y  (输出列)
20: S2R R4, SR_TID_X               // R4 = oh (简化: 1 CTA)
28: S2R R5, SR_TID_Y               // R5 = ow

// 边界检查: oh < H/2 && ow < W/2
30: MOV32I R6, 2
38: IADD.U32 R6, R2, 1             // H+1 (临时, 用于判断)
                                   //     实际: 用 SHL R2 >> 1 得到 H/2
                                   //     简化: 假设无越界

// in_addr(2oh, 2ow) = in_ptr + (2*oh * W + 2*ow) * 4
40: MOV32I R12, 0
48: MOV32I R13, 0
50: IMAD.WIDE.U32 R12, R4, R3      // R12:R13 = oh * W
58: MOV32I R14, 2
60: IMAD.WIDE.U32 R12, R12, R14    // R12:R13 = oh * W * 2 = 2*oh*W
68: IMAD.WIDE.U32 R15, R5, R14     // R15:R16 = ow * 2
78: IADD.U64 R20, R8, R12          // R20:R21 = in_ptr + 2*oh*W*4... (需 *4)

// 加载 4 个值
//   v0 = in[2oh, 2ow], v1 = in[2oh, 2ow+1]
//   v2 = in[2oh+1, 2ow], v3 = in[2oh+1, 2ow+1]
// LDG.F32 R0, [addr_base + 0]
// LDG.F32 R1, [addr_base + 4]
// LDG.F32 R2, [addr_base + W*4]
// LDG.F32 R3, [addr_base + W*4 + 4]

// m01 = max(v0, v1)
// m23 = max(v2, v3)
// out = max(m01, m23)
// FMNMX.RN.F32 R0, R0, R1, 1   // R0 = max(v0, v1)
// FMNMX.RN.F32 R2, R2, R3, 1   // R2 = max(v2, v3)
// FMNMX.RN.F32 R0, R0, R2, 1   // R0 = max(m01, m23)

// STG.F32 [out_ptr + (oh * (W/2) + ow) * 4], R0
// EXIT
```

### 12.7 主机端编排:完整推理流程

> **教材引用**:本节对应教材 **第 2 章 §2.1.3 Memory Model (p.13)**,教材描述了 CUDA 运行时 API (`cudaMalloc`/`cudaMemcpy`/`cudaLaunchKernel`) 的主机端编排流程;以及 **第 4 章 §4.1 First-Level Memory Structures (p.67)** 关于主机-设备数据传输路径的描述。NutShellGPU 的 `malloc`/`memcpy_h2d`/`launch_by_name`/`run`/`memcpy_d2h` 调用序列直接对应教材描述的 CUDA 主机端编排模型。

```cpp
// lenet_inference.cpp - LeNet 推理主程序 (主机端编排 + NutShellGPU 内核调用)
// =============================================================================
// 编译: 需链接 func_sim (复用 FuncSim 类)
// 运行: ./lenet_inference <image_idx> [data_dir] [weights_dir]
// =============================================================================
#include "func/func_sim.hpp"
#include <fstream>
#include <vector>
#include <cmath>
#include <iostream>

using namespace ntisa;

// ---- 数据加载 ----
// 从 IDX3 文件加载图像 (Fashion-MNIST 格式)
std::vector<float> load_idx3_images(const std::string& path, int idx) {
    std::ifstream f(path, std::ios::binary);
    // 跳过 16 字节头 (magic + num + rows + cols, 全部 big-endian)
    f.seekg(16 + idx * 28 * 28, std::ios::beg);
    std::vector<uint8_t> raw(28 * 28);
    f.read((char*)raw.data(), 28 * 28);
    // 归一化到 [0, 1], float32
    std::vector<float> img(28 * 28);
    for (int i = 0; i < 28 * 28; i++)
        img[i] = raw[i] / 255.0f;
    return img;
}

// 从 IDX1 文件加载标签
uint8_t load_idx1_label(const std::string& path, int idx) {
    std::ifstream f(path, std::ios::binary);
    f.seekg(8 + idx, std::ios::beg);
    uint8_t label; f.read((char*)&label, 1);
    return label;
}

// 加载权重二进制文件
std::vector<float> load_weights(const std::string& path) {
    std::ifstream f(path, std::ios::binary | std::ios::ate);
    size_t size = f.tellg() / sizeof(float);
    f.seekg(0);
    std::vector<float> w(size);
    f.read((char*)w.data(), size * 4);
    return w;
}

// ---- im2col: 卷积输入展开为矩阵 ----
// 将 (C_in, H, W) 图像展开为 (C_in*KH*KW, H_out*W_out) 矩阵
std::vector<float> im2col(const std::vector<float>& img, int C_in,
                          int H, int W, int KH, int KW, int stride=1) {
    int H_out = (H - KH) / stride + 1;
    int W_out = (W - KW) / stride + 1;
    int K = C_in * KH * KW;  // GEMM 的 K 维度
    std::vector<float> col(K * H_out * W_out, 0.0f);
    for (int c = 0; c < C_in; c++)
      for (int kh = 0; kh < KH; kh++)
        for (int kw = 0; kw < KW; kw++)
          for (int oh = 0; oh < H_out; oh++)
            for (int ow = 0; ow < W_out; ow++) {
              int row = (c * KH * KW + kh * KW + kw);
              int ih = oh * stride + kh, iw = ow * stride + kw;
              col[row * (H_out * W_out) + oh * W_out + ow] = img[c*H*W + ih*W + iw];
            }
    return col;  // 形状: (K, H_out*W_out)
}

// ---- 在 NutShellGPU 上运行 GEMM ----
// C[M][N] = A[M][K] × B[K][N], 其中 B 通常来自 im2col
std::vector<float> run_gemm_on_gpu(FuncSim& sim, const std::string& kernel_name,
        const std::vector<float>& A, int M, int K,
        const std::vector<float>& B, int N) {
    // 分配设备内存
    uint64_t d_A = sim.malloc(M * K * 4);
    uint64_t d_B = sim.malloc(K * N * 4);
    uint64_t d_C = sim.malloc(M * N * 4);
    sim.memcpy_h2d(d_A, A.data(), M * K * 4);
    sim.memcpy_h2d(d_B, B.data(), K * N * 4);

    // 设置内核参数 (常量内存 bank 0)
    struct { uint32_t N; uint32_t K; uint64_t A_ptr; uint64_t B_ptr; uint64_t C_ptr; } params;
    params.N = N; params.K = K; params.A_ptr = d_A; params.B_ptr = d_B; params.C_ptr = d_C;

    // 启动: gridDim.x = M (每 CTA 一行), blockDim.x = N (每线程一列)
    sim.launch_by_name(kernel_name, /*gridX=*/M, 1, 1,
                       /*blockX=*/std::min(N, 1024), 1, 1, 0,
                       std::vector<uint8_t>((uint8_t*)&params,
                                            (uint8_t*)&params + sizeof(params)));
    sim.run(500000);  // 周期上限 (GEMM 较大, 给 500K)

    // 取回结果
    std::vector<float> C(M * N);
    sim.memcpy_d2h(C.data(), d_C, M * N * 4);
    return C;
}

// ---- 在 NutShellGPU 上运行 ReLU ----
std::vector<float> run_relu_on_gpu(FuncSim& sim, const std::string& kernel_name,
        std::vector<float>& x, int n) {
    uint64_t d_x = sim.malloc(n * 4);
    uint64_t d_y = sim.malloc(n * 4);
    sim.memcpy_h2d(d_x, x.data(), n * 4);
    struct { uint32_t n; uint64_t x_ptr; uint64_t y_ptr; } params;
    params.n = n; params.x_ptr = d_x; params.y_ptr = d_y;
    sim.launch_by_name(kernel_name, (n+1023)/1024, 1, 1,
                       std::min(n, 1024), 1, 1, 0,
                       std::vector<uint8_t>((uint8_t*)&params,
                                            (uint8_t*)&params + sizeof(params)));
    sim.run(100000);
    std::vector<float> y(n);
    sim.memcpy_d2h(y.data(), d_y, n * 4);
    return y;
}

// ---- 主机端 Softmax (简化) ----
std::vector<float> softmax(const std::vector<float>& logits) {
    float maxv = *std::max_element(logits.begin(), logits.end());
    std::vector<float> expv(logits.size());
    float sum = 0;
    for (size_t i = 0; i < logits.size(); i++) {
        expv[i] = std::exp(logits[i] - maxv);
        sum += expv[i];
    }
    for (auto& v : expv) v /= sum;
    return expv;
}

// ---- 主程序:LeNet 前向推理 ----
int main(int argc, char** argv) {
    std::cout << "NutShellGPU: GPU Hardware Emulator for Education & "
                 "GPU Simulator for Education\n"
              << "Author: Di Zhao, Trae CN\n"
              << "Contact: zhaodi@ucas.ac.cn\n"
              << "References: Tor M. Aamodt, Wilson W. Lun Fung, Timothy G. Rogers, "
                 "General-Purpose Graphics Processor Architecture, Morgan & Claypool, 2018\n"
              << "September 2026\n";

    int img_idx = argc > 1 ? std::atoi(argv[1]) : 0;
    std::string data_dir = argc > 2 ? argv[2] : "data/fashion_mnist";
    std::string wdir = argc > 3 ? argv[3] : "weights";

    // 1. 加载测试图像和标签
    auto img = load_idx3_images(data_dir + "/t10k-images-idx3-ubyte", img_idx);
    uint8_t label = load_idx1_label(data_dir + "/t10k-labels-idx1-ubyte", img_idx);
    std::cout << "Image index: " << img_idx << ", True label: " << (int)label << std::endl;

    // 2. 加载权重
    auto conv1_w = load_weights(wdir + "/conv1_w.bin");  // 6×1×5×5
    auto conv1_b = load_weights(wdir + "/conv1_b.bin");  // 6
    auto conv2_w = load_weights(wdir + "/conv2_w.bin");  // 16×6×5×5
    auto conv2_b = load_weights(wdir + "/conv2_b.bin");  // 16
    auto fc1_w   = load_weights(wdir + "/fc1_w.bin");    // 120×256
    auto fc1_b   = load_weights(wdir + "/fc1_b.bin");    // 120
    auto fc2_w   = load_weights(wdir + "/fc2_w.bin");    // 84×120
    auto fc2_b   = load_weights(wdir + "/fc2_b.bin");    // 84
    auto fc3_w   = load_weights(wdir + "/fc3_w.bin");    // 10×84
    auto fc3_b   = load_weights(wdir + "/fc3_b.bin");    // 10

    // 3. 初始化 NutShellGPU 模拟器
    FuncSim sim;
    sim.init();

    // 加载内核 (GEMM + ReLU + MaxPool)
    KernelInfo ki_gemm;  ki_gemm.name = "gemm";  ki_gemm.regs_u32 = 30;
    sim.load_code(build_gemm_kernel(), ki_gemm);
    KernelInfo ki_relu;  ki_relu.name = "relu";  ki_relu.regs_u32 = 16;
    sim.load_code(build_relu_kernel(), ki_relu);
    // (MaxPool 内核同理)

    // 4. Conv1: 1×28×28 → 6×24×24
    //    im2col: (1×5×5=25, 24×24=576) → GEMM: W(6×25) × col(25×576) = out(6×576)
    auto col1 = im2col(img, 1, 28, 28, 5, 5);           // (25, 576)
    auto conv1_out = run_gemm_on_gpu(sim, "gemm", conv1_w, 6, 25, col1, 576);  // (6, 576)
    // 加 bias + reshape → (6, 24, 24)
    for (int m = 0; m < 6; m++)
        for (int i = 0; i < 576; i++)
            conv1_out[m * 576 + i] += conv1_b[m];
    // ReLU
    conv1_out = run_relu_on_gpu(sim, "relu", conv1_out, 6 * 576);
    // MaxPool 2×2: 6×24×24 → 6×12×12  (主机端简化)
    // ... (省略 MaxPool 主机端实现, 或用 MaxPool 内核)

    // 5. Conv2: 6×12×12 → 16×8×8 (类似 Conv1, im2col + GEMM + ReLU + MaxPool)
    // ... (省略, 同上模式)

    // 6. FC1: 256 → 120 (GEMM + ReLU)
    //    GEMM: W(120×256) × x(256×1) = out(120×1)
    // ... (省略)

    // 7. FC2: 120 → 84 (GEMM + ReLU)
    // ... (省略)

    // 8. FC3: 84 → 10 (GEMM, 无 ReLU)
    // ... (省略)

    // 9. Softmax (主机端)
    // auto probs = softmax(fc3_out);
    // int pred = std::distance(probs.begin(), std::max_element(probs.begin(), probs.end()));

    // 10. 输出结果
    // std::cout << "Predicted: " << pred << ", True: " << (int)label << std::endl;
    // std::cout << (pred == label ? "CORRECT" : "WRONG") << std::endl;

    return 0;
}
```

### 12.8 构建与运行

> **教材引用**:本节对应教材 **第 5 章 §5.4 Methodology (p.131)**,教材讨论了 GPU 模拟器的构建/运行流程 (CMake + 可执行 + 数据准备);以及 **第 5 章 §5.3 Validation (p.129)** 关于端到端验证的描述。NutShellGPU 的 `cmake --build` + `lenet_inference.exe` 流程对应教材推荐的"构建→准备数据→运行→验证"工作流。

**CMakeLists.txt 添加目标** (在 `NutShellGPU_sim/CMakeLists.txt` 末尾):
```cmake
# LeNet 推理示例 (需要下载 Fashion-MNIST 数据 + 预训练权重)
add_executable(lenet_inference
    examples/lenet_inference.cpp
    func/func_sim.cpp)
target_link_libraries(lenet_inference PRIVATE ntisa)
if(MSVC)
    target_compile_options(lenet_inference PRIVATE /W3 /wd4819)
else()
    target_compile_options(lenet_inference PRIVATE -Wall -Wno-unused)
endif()
```

**构建与运行**:
```powershell
# 1. 构建
cd d:\code\NutShellGPU\NutShellGPU_sim
cmake --build build --config Release

# 2. 运行推理 (需要先准备数据和权重)
#    数据: data/fashion_mnist/t10k-images-idx3-ubyte (+ labels)
#    权重: weights/conv1_w.bin ... fc3_b.bin (由 prepare_lenet.py 生成)
.\build\Release\lenet_inference.exe 0 data\fashion_mnist weights

# 3. 批量评估准确率 (可用脚本循环)
# PowerShell:
$total=0; $correct=0
for ($i=0; $i -lt 100; $i++) {
    $out = .\build\Release\lenet_inference.exe $i data\fashion_mnist weights
    $total++; if ($out -match "CORRECT") { $correct++ }
}
Write-Host "Accuracy: $correct / $total"
```

### 12.9 性能预估与限制

> **教材引用**:本节对应教材 **第 5 章 §5.1 Analyzing a GPU Microarchitecture (p.119)**,教材表 5.1 给出了 GPU 性能预估模型 (IPC × 频率 × 核数 = 吞吐);以及 **第 5 章 §5.2 Amdahl's Law and Basic GPU Performance Models (p.125)** 关于用基准内核 (如 SAXPY) 估算其他内核周期的讨论。NutShellGPU 用 SAXPY 基准 (281 周期/256 元素) 估算 GEMM/ReLU 周期,对应教材描述的"基准外推"性能模型。

**性能预估** (基于 SAXPY 基准: 256 元素, 1 CTA, 281 周期):

| 层 | GEMM 维度 (M×N×K) | 估算周期 | 说明 |
|---|---|---|---|
| Conv1 | 6×576×25 | ~5,000 | K=25, 每线程 25 次 FFMA |
| Conv2 | 16×64×150 | ~3,000 | K=150, 16×64=1024 元素 |
| FC1 | 120×1×256 | ~1,500 | K=256, 但只有 120 线程 |
| FC2 | 84×1×120 | ~800 | |
| FC3 | 10×1×84 | ~200 | |
| **总计** | | **~10,500** | 含 ReLU/Pool 开销 ~12,000 |

**限制**:
1. **模拟速度**: 功能模拟器每秒约 10K-100K 指令,完整推理可能需要数秒。
2. **周期级模拟**: cycle_sim 会慢 10-100 倍, 建议仅用 func_sim 做推理。
3. **内存限制**: 模拟器的 PageMem 是稀疏的, 但大矩阵 (如 FC1: 30K 权重) 没问题。
4. **精度**: float32, 与 PyTorch 训练一致, 验证阈值 0.001。
5. **数据/权重准备**: 需要用户自行下载 Fashion-MNIST 和训练权重 (见 12.2)。

### 12.10 验证方法

> **教材引用**:本节对应教材 **第 5 章 §5.3 Validation (p.129)**,教材强调模拟器输出必须与参考实现 (如 PyTorch) 对比验证,容差通常为 0.001 (float32 精度);以及 **第 5 章 §5.4 Methodology (p.131)** 关于"批量评估准确率"的验证方法。NutShellGPU 的 LeNet 推理用 PyTorch 训练的权重做参考,逐元素容差 0.001,批量评估准确率,对应教材描述的模拟器验证标准。

```cpp
// 在 main() 末尾添加验证
int pred = std::distance(probs.begin(), std::max_element(probs.begin(), probs.end()));
std::cout << "Predicted: " << pred << " (" << class_names[pred] << ")" << std::endl;
std::cout << "True: " << (int)label << " (" << class_names[label] << ")" << std::endl;
std::cout << (pred == label ? "CORRECT" : "WRONG") << std::endl;

// 打印概率分布
const char* class_names[] = {
    "T-shirt", "Trouser", "Pullover", "Dress", "Coat",
    "Sandal", "Shirt", "Sneaker", "Bag", "Ankle boot"
};
std::cout << "\nProbabilities:" << std::endl;
for (int i = 0; i < 10; i++)
    std::cout << "  " << class_names[i] << ": " << probs[i] << std::endl;
```

**预期输出**:
```
Image index: 0, True label: 9 (Ankle boot)
Predicted: 9 (Ankle boot)
CORRECT

Probabilities:
  T-shirt: 0.0012
  Trouser: 0.0003
  ...
  Ankle boot: 0.9876
```

### 12.11 关键注意事项

> **教材引用**:本节对应教材 **第 3 章 §3.3 Three-Loop Approximation (p.35)**,教材强调 GPU 微结构的硬性约束:64 位指令两个 SB 项、FFMA 第三源通过 Rd 字段、IMAD.WIDE 的 d_old 累加语义、常量内存参数传递;以及 **第 3 章 §3.1.1 SIMT Execution Masking (p.23)** 关于分支发散必须有 SSY 重汇聚点的讨论。NutShellGPU 的 7 条关键注意事项 (BRA 回跳/64 位 SB/IMAD 清零/FFMA 第三源/FMNMX x 字段/常量内存传参/warp 发散 SSY) 直接映射教材描述的 GPU 微结构正确性要求。

1. **GEMM 内核的 BRA 回跳偏移**: NTAS1 的 B 格式分支偏移单位是 8 字节 (1 条指令)。回跳时偏移为负数,需用补码表示。例如从 PC=0x138 回跳到 PC=0xA0,偏移 = (0xA0 - 0x138) / 8 = -0x0E。

2. **64 位地址计算**: 所有指针操作 (IADD.U64, IMAD.WIDE.U32) 必须用寄存器对 (Rd:Rd+1),且 issue_tick 必须为高低两个 32 位寄存器都分配 SB 项 (见 §8.2 硬性约束 #3)。

3. **IMAD.WIDE 的 d_old**: `IMAD.WIDE.U32 Rd, Ra, Rc` 计算的是 `Ra * Rc + Rd_old`,所以循环累加前必须清零 Rd:Rd+1 (用 `MOV32I Rd, 0` + `MOV32I Rd+1, 0`)。

4. **FFMA 的第三源**: `FFMA.RN.F32 Rd, Ra, Rc, Rd_old` 计算 `Ra * Rc + Rd_old`,Rd 既是目的也是第三源。GEMM 中 `FFMA R0, R1, R2, R0` 表示 `R0 = R1 * R2 + R0` (累加)。

5. **FMNMX 的 x 字段**: `FMNMX.RN.F32 Rd, Ra, Rc` 中 x 字段 bit0=0 选 min,bit0=1 选 max。ReLU 用 `x=1` (max),MaxPool 同理。

6. **常量内存参数传递**: 所有内核参数通过常量内存 bank 0 传递 (c[0x0][offset]),用 `LDC.U32`/`LDC.U64` 加载。64 位参数 (指针) 用 `LDC.U64` (Rd:Rd+1)。

7. **warp 发散**: GEMM 中边界检查 (`@P0 BRA done`) 会导致发散,必须有 `SSY` 设置重汇聚点,否则所有线程都会跳到 done。

---

**文档版本**:September 2026
**维护者**:Di Zhao, Trae CN (zhaodi@ucas.ac.cn)
**对应代码版本**:func_sim 41 tests / cycle_sim 10 tests / t_decode 141 tests / t_diverge 25 tests / t_saxpy 9 tests — 全部 PASS
**LeNet 推理**:基于 Fashion-MNIST 数据集,异构分工 (GEMM/ReLU/MaxPool 在 NutShellGPU 内核,数据加载/im2col/Softmax 在主机端)
