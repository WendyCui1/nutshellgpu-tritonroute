<!-- =============================================================================
NutShellGPU: GPU Hardware Emulator for Education & GPU Simulator for Education
Author: Di Zhao, Trae CN
Contact: zhaodi@ucas.ac.cn
References: Tor M. Aamodt, Wilson W. Lun Fung, Timothy G. Rogers,
            General-Purpose Graphics Processor Architecture,
            Morgan & Claypool, 2018
September 2026
============================================================================= -->

# Newton NutShellGPU 模拟器项目

> 教材版通用图形处理器（GPGPU）完整仿真套件
> 架构代号：**Newton**　芯片型号：**NutShellGPU**　计算核心：**NSM**
> 基线对标：NVIDIA Fermi/Kepler 时代已公开资料
> 依据教材：Aamodt/Fung/Rogers《General-Purpose Graphics Processor Architectures》2018（GPGPU-Sim 作者所著）

---

## 1. 项目概览

本项目是一套**自洽、可完全仿真**的教学 GPU 规范与实现，包含三类交付物：

| 交付物 | 目录 | 语言 | 性质 |
|---|---|---|---|
| 架构规格书（6 册） | `NutShellGPU_spec/` | Markdown | 权威定义 |
| 软件模拟器（功能 + 周期） | `NutShellGPU_sim/` | C++17 | ISA 精确 + 微结构精确 |
| 硬件模拟器（RTL） | `NutShellGPU_hw/rtl/` | SystemVerilog | 电路级建模 |

三者共用同一套 NTAS1 指令集、内核启动 ABI、存储映像、测试用例。**功能模拟器的输出是周期模拟器与 RTL 的黄金参考（golden reference）**。

---

## 2. NutShellGPU 关键参数

| 项目 | 参数 |
|---|---|
| 核心时钟 | 1000 MHz（1 周期 = 1.0 ns） |
| NSM 数量 | 16（每 GPC 4 个，共 4 GPC） |
| 每 NSM warp 槽 | 64（最多 2048 线程） |
| Warp 大小 | 32 线程 |
| 每 NSM 寄存器 | 64K × 32bit，4 bank |
| 每 NSM shared memory | 48 KB（32 bank × 32 bit） |
| 每 NSM L1D | 16 KB（4 路，128B 行，4 扇区） |
| L2 总容量 | 1.5 MB（12 切片 × 128 KB） |
| GDDR5 通道 | 6（每通道 32-bit，8 bank） |
| 设备内存 | 6 GiB |
| 聚合带宽 | 120 GB/s |
| 峰值 FP32 算力 | 1.024 TFLOPS |
| 片上互连 | 全交叉开关（16 NSM + 6 MP 端口） |

---

## 3. 目录结构

```
d:\code\NutShellGPU\
├── README.md                       本文件
│
├── NutShellGPU_spec/                     架构规格书（6 册）
│   ├── 00_总览与配置参数.md         系统视图、参数表、延迟表、INI 配置
│   ├── 01_编程模型与ABI.md         GRID/CTA/warp/thread、存储空间、SAXPY 示例
│   ├── 02_NTAS1指令集手册.md       64 位定长 ISA、R/I/B/M/MI 五种格式
│   ├── 03_NSM_SIMT核心微结构.md    五级流水线、SIMT 栈、记分牌、operand collector
│   ├── 04_存储系统微结构.md         shared/L1/L2/DRAM、NoC、访存调度
│   └── 05_模拟器实现契约.md         模块划分、接口、确定性、测试集、验收
│
├── NutShellGPU_sim/                      C++ 软件模拟器
│   ├── CMakeLists.txt              构建脚本（C++17，MSVC/GCC/Clang 三路径）
│   ├── isa/
│   │   ├── ntisa.hpp               共享解码器 + 指令语义（功能/周期共用）
│   │   └── ntas_enc.hpp            编码辅助 + 测试向量
│   ├── func/
│   │   ├── func_sim.hpp            功能模拟器头：warp 状态、SIMT 栈、存储模型
│   │   ├── func_sim.cpp            功能模拟器实现（84KB）
│   │   └── main.cpp                入口 + 测试框架
│   ├── timing/
│   │   ├── cycle_sim.hpp           周期模拟器头：流水线、记分牌、统计
│   │   ├── cycle_sim.cpp           周期模拟器实现（含 stats.json 输出）
│   │   └── main.cpp                周期模拟器入口
│   └── tests/
│       ├── t_decode.cpp            解码器单元测试
│       ├── t_saxpy.cpp             SAXPY 端到端测试
│       └── t_diverge.cpp           分歧栈快照测试
│
└── NutShellGPU_hw/                       SystemVerilog 硬件模拟器
    └── rtl/
        ├── NutShellGPU_pkg.sv            参数/枚举/结构体/解码函数
        ├── NutShellGPU_defines.svh       宏定义头
        ├── simt_stack.sv           SIMT 栈状态机（SSY/BRA/EXIT/R1/R2）
        ├── scoreboard.sv           Coon 式记分牌（4 项/warp）
        ├── operand_collector.sv    8 收集器 + 4-bank RF + 冲突 replay
        ├── l1d.sv                  L1D + PRT(32) + WDB(16)
        ├── noc.sv                  全交叉开关（16+6 端口，REQ/RSP 双 VC）
        ├── l2.sv                   L2 切片（128KB，8 路，扇区化，MSHR）
        ├── dram_ctrl.sv            GDDR5 控制器（FR-FCFS，行缓冲 FSM）
        ├── nsm.sv                  NSM 顶层（F-D-I-R-E-W 五级流水线）
        └── tb_nsm.sv               测试平台（MOV32I + EXIT）
```

---

## 4. 架构要点

### 4.1 编程模型
- **层次结构**：Grid → CTA（线程块）→ Warp（32 线程）→ Thread
- **CTA 约束**：线程数 ≤ 1024，shared memory ≤ 48 KB
- **存储空间**：global / local / shared / const / param，外加 flat 地址窗口
- **启动 ABI**：参数经 param space 传入，入口 PC 对齐 8 字节

### 4.2 指令集 NTAS1
- **定长 64 位**编码，5 种格式：
  - **R 型**：OP(7) + guard(7) + m(4) + d/a/c/x/y（寄存器操作数）
  - **I 型**：OP(7) + guard(7) + m(4) + d + imm32
  - **B 型**：OP(7) + guard(7) + m(4) + imm26（分支目标相对偏移）
  - **M 型**：OP(7) + guard(7) + m(4) + d/a/c + x(space,width,hint) + imm16/26
  - **MI 型**：OP(7) + guard(7) + m(4) + d + x + imm32（带立即数的访存）
- **谓词执行**：每条指令带 guard 位（使能位 + 极性位 + 谓词寄存器号），形成 warp 内活动掩码
- **指令类别**：数据传送、整数、浮点、谓词、控制流（含 SSY/BRA/RET/BAR/EXIT）、访存（LD/ST/ATOM/RED）

### 4.3 SIMT 核心五级流水线
```
Fetch → Decode → Issue → Read-operand → Execute → Writeback
  F        D        I          R           E         W
```
- **SIMT 栈**：SSY 设置再收敛点；分歧分支压栈 {rpc, nextpc, mask}；R1/R2 出栈规则
- **记分牌**：Coon 式，4 项/warp，跟踪目的寄存器依赖，写回时清除
- **Operand Collector**：8 个收集器单元，4-bank 寄存器堆，bank 冲突 → replay（不 stall）
- **结构性冒险**：一律用指令 replay 处理，不向流水线深处传播全局 stall

### 4.4 存储层次
```
Thread → Lane → Operand Collector → RF (4 bank)
                                   → Shared (32 bank, 冲突 replay)
                                   → L1D (16KB, 4-way, PRT 32, WDB 16)
                                       ↓ NoC (crossbar, 16+6 端口)
                                   → L2 (12 切片 × 128KB, 8-way, sector)
                                       → ROP 原子单元
                                       → DRAM (6 通道 GDDR5, 8 bank, FR-FCFS)
```
- **L1D**：VI/VT，128B 行 × 4×32B 扇区，PRT（MSHR）32 项，WDB 16 项
- **NoC**：256B 粒度地址交织到 6 个 MP，REQ/RSP 双虚通道，round-robin 仲裁（平局小编号胜）
- **L2**：扇区化，write-back，LRU 替换，MSHR 管理未命中
- **DRAM**：FR-FCFS 调度，行缓冲命中优先；FSM：IDLE → ACTIVATE → READ/WRITE → PRECHARGE

---

## 5. 构建与运行

### 5.1 C++ 软件模拟器

**依赖**：C++17 编译器（MSVC / GCC / Clang 任一），CMake ≥ 3.15

**构建**：
```powershell
cd d:\code\NutShellGPU\NutShellGPU_sim
cmake -B build -S .
cmake --build build --config Release
```

**运行测试**：
```powershell
# 解码器单元测试
.\build\Release\t_decode.exe

# SAXPY 端到端测试（spec 01 册 §4 SAXPY 示例）
.\build\Release\t_saxpy.exe

# 分歧栈快照测试
.\build\Release\t_diverge.exe

# 功能模拟器主程序
.\build\Release\func_sim.exe

# 周期模拟器主程序（输出 stats.json）
.\build\Release\cycle_sim.exe
```

**输出**：
- 功能模拟器：内存映像 + 指令轨迹（可选 CSV）
- 周期模拟器：`stats.json`（周期数、发射数、各类 stall、cache 命中率、DRAM 行命中/缺失等）

### 5.2 SystemVerilog 硬件模拟器

**依赖**：任意 SystemVerilog 仿真器（ModelSim / QuestaSim / VCS / Riviera / Icarus Verilog 12+ / Verilator）

**编译 RTL**（以 iverilog 为例）：
```powershell
cd d:\code\NutShellGPU\NutShellGPU_hw\rtl
iverilog -g2012 -o tb_nsm.vvp NutShellGPU_pkg.sv simt_stack.sv scoreboard.sv operand_collector.sv l1d.sv noc.sv l2.sv dram_ctrl.sv nsm.sv tb_nsm.sv
vvp tb_nsm.vvp
```

**ModelSim/Questa 流程**：
```tcl
vlog -sv NutShellGPU_pkg.sv simt_stack.sv scoreboard.sv operand_collector.sv l1d.sv noc.sv l2.sv dram_ctrl.sv nsm.sv tb_nsm.sv
vsim -c tb_nsm
run -all
```

**测试平台**（`tb_nsm.sv`）：
- 加载程序：`MOV32I R0, 0x42` + `EXIT`
- 驱动时钟/复位
- 检查 `R0 == 0x42`，输出 PASS/FAIL

---

## 6. 测试用例

| 测试 | 文件 | 验证内容 | 依据 |
|---|---|---|---|
| 解码器 | `t_decode.cpp` | NTAS1 各格式指令解码正确性 | 02 册 §3-7 |
| SAXPY | `t_saxpy.cpp` | 端到端：Y[i] = a*X[i] + Y[i]，含 IMAD/SHF/LD/ST/BRA/SETP | 01 册 §4 |
| 分歧栈 | `t_diverge.cpp` | SSY/BRA 分歧压栈、R1/R2 再收敛、栈快照导出 | 03 册 §4 |
| NSM RTL | `tb_nsm.sv` | 流水线写回路径（MOV32I → R0） | 03 册 §3 |

---

## 7. 配置（INI 格式）

所有微结构参数集中可覆盖，见 `NutShellGPU_spec/00_总览与配置参数.md` §8。例：
```ini
[gpu]
gpu_clock = 1000
n_nsm = 16

[nsm]
n_warps_per_nsm = 64
n_rf = 65536
n_shared = 49152
n_l1d = 16384
l1_latency = 30
shared_latency = 4

[l2]
n_slices = 12
l2_latency = 180

[dram]
n_channels = 6
tCAS = 4
tRCD = 4
tRP = 4
tRAS = 8
```

**合法性断言**（模拟器启动时强制）：`smem + l1d == 64KiB`；`l2 切片数 = 2 × n_mem`；`burst/sector/line 整除`；`warp = 32 固定`。

---

## 8. 确定性要求

两个模拟器均**不得有任何非确定源**：
- 仲裁平局一律"编号小者胜"
- 无随机源、无线程竞争
- 相同输入 → 逐字节相同的输出
- 周期模拟器在无竞争时必须复现 spec §5 的名义延迟表（±0）

---

## 9. 已知问题与后续工作

### 已知问题
1. **RTL 功能 bug**：`tb_nsm.sv` 跑 MOV32I 时 `R0=0x00` 而非期望 `0x42`，写回路径需调试
2. **L1D 端口位宽警告**：`nsm.sv` 例化 `l1d.sv` 时 `req_space/width/hint` enum 与 8 位端口不匹配（4 个 elaboration 警告，当前测试未触发）
3. **C++ 编译验证**：MSVC Release 已编出 build/Release/ 下 func_sim.exe / cycle_sim.exe / t_decode.exe / t_saxpy.exe / t_diverge.exe；但 BAR 指令 sync 模式字段位置 bug（X[5:4] vs m）待修

### 建议后续工作
- 修复 RTL MOV32I 写回 bug（优先）
- 修复 BAR sync 模式字段 bug 后重跑 t_decode / t_saxpy / t_diverge 回归
- 补充 nt-diff 差分校验工具（spec 05 册 S4）
- 补充 NoC/L2/DRAM 各自的 testbench
- 实现 ntas-as / ntas-dis 汇编反汇编器（spec 05 册 S1）

---

## 10. 文档引用

阅读顺序建议：
1. `NutShellGPU_spec/00_总览与配置参数.md` — 先建立全局视图
2. `NutShellGPU_spec/01_编程模型与ABI.md` — 理解软件视角
3. `NutShellGPU_spec/02_NTAS1指令集手册.md` — ISA 细节
4. `NutShellGPU_spec/03_NSM_SIMT核心微结构.md` — 核心微结构
5. `NutShellGPU_spec/04_存储系统微结构.md` — 存储层次
6. `NutShellGPU_spec/05_模拟器实现契约.md` — 实现入口（AI coding 任务分解起点）

**编码/指令语义以 02 册为准；微结构以 03/04 册为准；模块接口以 05 册为准。** 三者冲突时，前者优先。
