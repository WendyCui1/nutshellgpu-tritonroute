// =============================================================================
// NutShellGPUbackend.v —— OpenROAD 后端大作业基线顶层
// -----------------------------------------------------------------------------
// 原始 NSM 规模（64 warp × 32 lane × 256 reg × 32bit，RF 就有 16.7M 个触发器，
// 外加 8K×64 IMEM / 16KiB L1D）在 sky130_hd 上是几百万门量级，2 核 10GB
// 内存根本走不到 Detail Route。这里不动 ISA/流水线语义，只做容量裁剪：
//
//   NUM_WARPS 64 -> 2   RF 524288 -> 32768 个触发器（64 线程 × 16 reg × 32bit）
//   IMEM_SIZE 1024 -> 64  指令存储 65536 -> 4096 个触发器
//   RF_REGS  256 -> 16  每线程只保留 R0..R15（基线测试程序只用 R0）
//   L1D 走 pkg 裁剪：16KiB -> 2KiB，PRT 32 -> 8，WDB 16 -> 4
//
// 估算总触发器约 4 万量级，综合后门级实例约 6~9 万，30% 利用率下 Die 约
// 2mm²，是 10GB 内存可完整布通的规模。noc/l2/dram_ctrl 未被 nsm 例化，
// 不进 rtl.f，从源头排除 1.5MiB L2 与 22 端口交叉开关。
// =============================================================================

module NutShellGPUbackend #(
    parameter NSM_ID    = 0,
    parameter NUM_WARPS = 2,      // 基线只保留 2 个 warp 槽（不能取 1，clog2 会变 0 宽）
    parameter NUM_LANES = 32,     // warp 宽度（ISA 标准 32；期末手算与后端裁剪取 4/8）
    parameter IMEM_SIZE = 64,     // 64 条 64-bit 指令 = 512 字节
    parameter RF_REGS   = 16,     // R0..R15
    parameter STACK_DEPTH = 32   // 分歧栈深（lanes=4/8 考试口径可裁到 8；勿改名 SIMT_STACK_DEPTH）
) (
    input  logic        clk,
    input  logic        rst_n,

    // 指令加载口（位宽随 IMEM_SIZE 收窄）
    input  logic                          imem_load,
    input  logic [$clog2(IMEM_SIZE)-1:0]  imem_addr,
    input  logic [63:0]                   imem_data,

    // warp 启动口
    input  logic                           warp_init,
    input  logic [$clog2(NUM_WARPS)-1:0]   warp_init_id,
    input  logic [63:0]                    warp_init_entry_pc,
    input  logic [NUM_LANES-1:0]           warp_init_mask,

    // RF 旁路读口（tb / 回片调试用）
    input  logic [7:0]   rf_rd_reg,
    output logic [31:0]  rf_rd_data,

    // 状态输出
    output logic        warp_done,
    output logic [31:0] inst_count,
    output logic [31:0] cycle_count,
    output logic [63:0] cur_pc_out
);

    nsm #(
        .NSM_ID(NSM_ID),
        .NUM_WARPS(NUM_WARPS),
        .NUM_LANES(NUM_LANES),
        .IMEM_SIZE(IMEM_SIZE),
        .RF_REGS(RF_REGS),
        .STACK_DEPTH(STACK_DEPTH)
    ) u_nsm (
        .clk(clk),
        .rst_n(rst_n),
        .imem_load(imem_load),
        .imem_addr(imem_addr),
        .imem_data(imem_data),
        .warp_init(warp_init),
        .warp_init_id(warp_init_id),
        .warp_init_entry_pc(warp_init_entry_pc),
        .warp_init_mask(warp_init_mask),
        .rf_rd_reg(rf_rd_reg),
        .rf_rd_data(rf_rd_data),
        .warp_done(warp_done),
        .inst_count(inst_count),
        .cycle_count(cycle_count),
        .cur_pc_out(cur_pc_out)
    );

endmodule
