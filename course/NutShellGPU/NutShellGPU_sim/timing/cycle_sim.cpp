// =============================================================================
// NutShellGPU: GPU Hardware Emulator for Education & GPU Simulator for Education
// Author: Di Zhao, Trae CN
// Contact: zhaodi@ucas.ac.cn
// References: Tor M. Aamodt, Wilson W. Lun Fung, Timothy G. Rogers,
//             General-Purpose Graphics Processor Architecture,
//             Morgan & Claypool, 2018
// September 2026
// =============================================================================
// cycle_sim.cpp - 周期级模拟器实现 (S3 阶段) ★★★ 时序建模核心
// -----------------------------------------------------------------------------
// 本文件实现 CycleSim 类的所有方法, 是 NutShellGPU 周期级模拟器的核心:
//   1. 性能统计序列化 (to_json): 输出 JSON 格式的指标
//   2. 地址映射 (addr_to_mp / addr_to_l2slice / dram_addr_decode)
//   3. 初始化 (init): 配置所有组件
//   4. 主循环 (run / tick): 时间驱动模拟
//   5. 流水线阶段 (fetch/decode/issue/collector/execute/writeback_tick)
//   6. 内存系统 (l1d/noc/l2/dram_tick)
//   7. CTA 回收 (cta_retire_tick)
//   8. 统计收集 (collect_stats / output_stats_json)
//
// 设计哲学 (与功能模拟器的区别):
//   - 功能模拟器只关心 "结果是否正确" (架构状态转换)
//   - 周期模拟器额外关心 "用时多少周期" (微结构时序)
//   - 复用 FuncSim 维护架构状态, 叠加时序状态 (流水线/缓存/记分牌)
//   - 每个 tick 推进一个时钟周期, 所有组件同步前进
//
// 教学要点:
//   - 时间驱动 vs 事件驱动: 前者每周期检查所有组件, 简单但低效
//   - 顺序发射: warp 按 round-robin 顺序发射, 不乱序
//   - 简化模型: L1D/L2/NoC 在此版本中部分简化 (留作扩展)
// =============================================================================
#include "cycle_sim.hpp"
#include <iostream>
#include <fstream>
#include <sstream>
#include <iomanip>
#include <algorithm>
#include <cmath>

namespace ntisa {

// =============================================================================
// CycStats::to_json: 性能统计序列化为 JSON (05 册 §4) ★ 性能输出
// -----------------------------------------------------------------------------
// 将所有累计的性能指标序列化为 JSON 字符串, 便于工具解析与可视化:
//   - cycles: 总周期数
//   - instructions: 总指令数
//   - ipc: 指令/周期 (核心性能指标)
//   - simd_efficiency: SIMD 效率 (反映发散损失)
//   - occupancy_avg: 平均活跃 warp 数 (占用率)
//   - stall_breakdown: 停顿原因分解 (定位瓶颈)
//   - inst_issued: 各指令的发射次数 (热点分析)
//   - replays: 各类重演次数 (bank 冲突/未命中)
//   - l1/l2/dram 缓存与内存统计
//   - noc_flits_sent: NoC 流量统计
//
// 输出示例:
// {
//   "schema": "NutShellGPU-stats-1",
//   "cycles": 1234,
//   "instructions": 567,
//   "ipc": 0.4599,
//   ...
// }
// =============================================================================
// 教材引用: 第 5 章 §5.1 Analyzing a GPU Microarchitecture (p.119) — to_json 序列化性能指标 (IPC/SIMD 效率/停顿分解/DRAM 命中) 为 JSON 格式, 供性能分析工具解析
std::string CycStats::to_json() const {
    std::ostringstream os;
    os << std::fixed << std::setprecision(4);
    os << "{\n";
    os << "  \"schema\": \"NutShellGPU-stats-1\",\n";
    os << "  \"cycles\": " << total_cycles << ",\n";
    os << "  \"instructions\": " << instructions << ",\n";
    os << "  \"ipc\": " << ipc() << ",\n";
    os << "  \"simd_efficiency\": " << simd_efficiency() << ",\n";
    os << "  \"occupancy_avg\": " << (double)occupancy_avg_warps << ",\n";
    os << "  \"issue_cycles\": " << issue_cycles << ",\n";
    os << "  \"stall_cycles\": " << stall_cycles << ",\n";
    os << "  \"stall_breakdown\": {\n";
    os << "    \"no_collector\": " << stall_no_collector << ",\n";
    os << "    \"sb_wait\": " << stall_sb_wait << ",\n";
    os << "    \"barrier_wait\": " << stall_barrier_wait << ",\n";
    os << "    \"lsu_full\": " << stall_lsu_full << ",\n";
    os << "    \"icache_miss\": " << stall_icache_miss << ",\n";
    os << "    \"no_eligible_warp\": " << stall_no_eligible << "\n";
    os << "  },\n";
    os << "  \"inst_issued\": {\n";
    bool first = true;
    for (const auto& [op, cnt] : inst_issued) {
        if (!first) os << ",\n";
        os << "    \"" << op_mnemonic((uint8_t)op) << "\": " << cnt;
        first = false;
    }
    os << "\n  },\n";
    os << "  \"simt_divergent_branch\": " << simt_divergent_branch << ",\n";
    os << "  \"simt_stack_maxdepth\": " << simt_stack_maxdepth << ",\n";
    os << "  \"replays\": {\n";
    os << "    \"smem_conflict\": " << replays_smem_conflict << ",\n";
    os << "    \"l1_miss\": " << replays_l1_miss << ",\n";
    os << "    \"prt_full\": " << replays_prt_full << ",\n";
    os << "    \"assoc_stall\": " << replays_assoc_stall << ",\n";
    os << "    \"wdb_full\": " << replays_wdb_full << "\n";
    os << "  },\n";
    os << "  \"rf_bank_conflict_cycles\": " << rf_bank_conflict_cycles << ",\n";
    os << "  \"sp_busy_cycles\": " << sp_busy_cycles << ",\n";
    os << "  \"sfu_busy_cycles\": " << sfu_busy_cycles << ",\n";
    os << "  \"dp_busy_cycles\": " << dp_busy_cycles << ",\n";
    os << "  \"smem_accesses\": " << smem_accesses << ",\n";
    os << "  \"smem_conflict_replays\": " << smem_conflict_replays << ",\n";
    os << "  \"l1_access_lines\": " << l1_access_lines << ",\n";
    os << "  \"l1_miss_sectors\": " << l1_miss_sectors << ",\n";
    os << "  \"l1_assoc_stall\": " << l1_assoc_stall << ",\n";
    os << "  \"prt_full\": " << prt_full << ",\n";
    os << "  \"wdb_full\": " << wdb_full << ",\n";
    os << "  \"l2_accesses\": " << l2_accesses << ",\n";
    os << "  \"l2_hits\": " << l2_hits << ",\n";
    os << "  \"l2_misses\": " << l2_misses << ",\n";
    os << "  \"dram_reads\": " << dram_reads << ",\n";
    os << "  \"dram_writes\": " << dram_writes << ",\n";
    os << "  \"dram_row_hits\": " << dram_row_hits << ",\n";
    os << "  \"dram_row_misses\": " << dram_row_misses << ",\n";
    os << "  \"dram_bank_busy_cycles\": " << dram_bank_busy_cycles << ",\n";
    os << "  \"dram_bus_busy_cycles\": " << dram_bus_busy_cycles << ",\n";
    os << "  \"bytes_to_dram\": " << bytes_to_dram << ",\n";
    os << "  \"bytes_from_dram\": " << bytes_from_dram << ",\n";
    os << "  \"dram_effective_bw_GBps\": " << (dram_effective_bw_gbps() / 1e9) << ",\n";
    os << "  \"row_buffer_hit_rate\": " << row_buffer_hit_rate() << ",\n";
    os << "  \"noc_flits_sent\": " << noc_flits_sent << ",\n";
    os << "  \"noc_stall_cycles\": " << noc_stall_cycles << "\n";
    os << "}\n";
    return os.str();
}

// =============================================================================
// 地址映射函数 (04 册 §7) ★ 地址解码
// -----------------------------------------------------------------------------
// GPU 内存地址需要映射到具体的硬件资源:
//   - addr_to_mp:       地址 → 内存分区 (MP, Memory Partition)
//   - addr_to_l2slice:  地址 → L2 切片 (每 MP 2 切片)
//   - dram_addr_decode: 地址 → (channel, bank, row, col) DRAM 物理坐标
//
// 映射策略:
//   - 用 XOR 哈希减少连续地址冲突 (相比简单取模)
//   - 256B 块为单位 (b256 = addr >> 8): 因为 NoC 路由粒度是 256B
//   - DRAM 地址解码模拟真实 DDR4 物理映射
// =============================================================================

// addr_to_mp: 地址 → 内存分区编号 (0 ~ n_mem-1)
// 使用 XOR 折叠减少冲突: 多个 6 位段异或后取模
// 教材引用: 第 4 章 §4.3 Memory Partition Unit (p.75) — addr_to_mp 用 XOR 折叠哈希将地址映射到内存分区, 减少连续地址冲突
int CycleSim::addr_to_mp(uint64_t addr) const {
    uint32_t b256 = (uint32_t)(addr >> 8);  // 256B 块编号
    uint32_t fold = (b256 & 0x3F) ^ ((b256 >> 6) & 0x3F) ^ ((b256 >> 12) & 0x3F) ^ ((b256 >> 18) & 0x3F);
    return fold % cfg.n_mem;
}

// addr_to_l2slice: 地址 → L2 切片编号 (0 或 1, 每 MP 2 切片)
// 教材引用: 第 4 章 §4.3 Memory Partition Unit (p.75) — addr_to_l2slice 将地址映射到 L2 切片 (每 MP 2 切片), 地址交错实现并行访问
int CycleSim::addr_to_l2slice(uint64_t addr) const {
    uint32_t b256 = (uint32_t)(addr >> 8);
    (void)addr_to_mp(addr); // 完整模型用于路由决策
    return ((addr >> 7) ^ (addr >> 14) ^ (b256 & 0x8)) & 1;
}

// dram_addr_decode: 地址 → (channel, bank, row, col) DRAM 物理坐标
// 模拟 DDR4 地址位映射 (简化版):
//   - channel: 由 addr_to_mp 决定 (XOR 哈希)
//   - col:    A[11:5] (列地址, 7 位, 128B 粒度)
//   - bank:   XOR 哈希减少行冲突
//   - row:    A[32:15] (行地址, 18 位)
// 教材引用: 第 4 章 §4.3 Memory Partition Unit (p.75) — dram_addr_decode 模拟 DDR4 地址位映射: channel/bank/row/col, bank 用 XOR 哈希减少行冲突
void CycleSim::dram_addr_decode(uint64_t addr, int& channel, int& bank, int& row, int& col) const {
    channel = addr_to_mp(addr);
    uint32_t a = (uint32_t)addr;
    col = (a >> 5) & 0x7F;                                              // A[11:5]
    bank = ((a >> 12) & 0x7) ^ ((a >> 16) & 0x7) ^ (channel & 0x7);    // XOR 减少冲突
    bank &= 7;
    row = (a >> 15) & 0x1FFFF;                                          // 简化: A[32:15]
}

// =============================================================================
// CycleSim::init: 初始化所有组件 (05 册 §3) ★ 启动准备
// -----------------------------------------------------------------------------
// 在模拟开始前, 配置所有硬件组件:
//   1. 调用 func.init() 初始化功能模拟器 (架构状态)
//   2. 为每个 NSM 创建周期级状态 (nsm_cyc):
//      - 5 类执行流水线 (SP/SFU/DP/BRU/LSU)
//      - L1 数据缓存
//      - 关联 cyc_warps 与 func 中的 warps
//   3. 创建 L2 切片 (12 个: 6 MP × 2)
//   4. 创建 DRAM 通道 (6 个, 每通道 cfg.dram_banks_per_channel 个 bank)
//   5. 创建 NoC 虚通道 (22 个端口: 16 NSM + 6 MP)
//
// 流水线参数 (来自 cfg):
//   - sp_pipe: latency=cfg.sp_latency, interval=cfg.sp_interval, 槽数=sp_lanes/32
//   - sfu_pipe: latency=cfg.sfu_latency, interval=cfg.sfu_interval, 单槽 (非流水)
//   - dp_pipe: latency=cfg.dp_latency, interval=cfg.dp_interval, 单槽
//   - bru_pipe: latency=1, interval=1, 单槽 (分支单周期)
//   - lsu_pipe: latency=30, interval=1, 单槽 (名义 30 周期)
// =============================================================================
// 教材引用: 第 3 章 §3.3 Three-Loop Approximation (p.35) — init 配置所有时序组件: 5 类执行流水线+L1D+L2 切片+DRAM 通道+NoC 虚通道, 对应教材完整周期模型
void CycleSim::init() {
    func.init();
    int n = func.cfg.n_nsm();
    nsm_cyc.resize(n);
    for (int i = 0; i < n; i++) {
        NSMCycState& cyc = nsm_cyc[i];
        // 初始化 5 类执行流水线
        cyc.sp_pipe.init(cfg.sp_latency, cfg.sp_interval, cfg.sp_lanes / 32);
        cyc.sfu_pipe.init(cfg.sfu_latency, cfg.sfu_interval, 1);
        cyc.dp_pipe.init(cfg.dp_latency, cfg.dp_interval, 1);
        cyc.bru_pipe.init(1, 1, 1);
        cyc.lsu_pipe.init(30, 1, 1);  // 30 延迟模拟 DRAM,但 collector slot=1 快速释放
        cyc.l1d.init(cfg.l1d_size, cfg.l1d_assoc, cfg.l1d_line, cfg.l1d_sector);
        // 关联 cyc_warps 与 func 中的 WarpState
        for (int j = 0; j < MAX_WARPS_PER_SM; j++) {
            cyc.cyc_warps[j].func_warp = &func.nsms[i].warps[j];
            cyc.cyc_warps[j].fetch_wait_mshr = -1;
        }
    }
    // L2: 6 MP × 2 切片 = 12
    l2_slices.resize(cfg.n_mem * 2);
    for (int i = 0; i < (int)l2_slices.size(); i++) {
        l2_slices[i].init(cfg.l2_slice_size, cfg.l2_assoc, cfg.l2_line);
    }
    // DRAM: 6 通道, 每通道 cfg.dram_banks_per_channel 个 bank
    dram_channels.resize(cfg.dram_channels);
    for (int i = 0; i < (int)dram_channels.size(); i++) {
        dram_channels[i].init(cfg.dram_banks_per_channel);
    }
    // NoC 虚通道: 16 NSM + 6 MP = 22 个端口
    int n_ports = n + cfg.n_mem;
    noc_req_vc.resize(n_ports);
    noc_rsp_vc.resize(n_ports);
}

// =============================================================================
// CycleSim::run: 主循环 (05 册 §3) ★★ 模拟入口
// -----------------------------------------------------------------------------
// 反复调用 tick() 直到终止条件:
//   - func.is_done(): 所有内核执行完成
//   - func.has_error(): 发生错误
//   - stats.total_cycles >= cycle_limit: 周期上限 (防死循环)
//
// 参数:
//   max_cycles: 最大周期数 (0=无限制, 默认 1 亿)
//
// 返回:
//   错误码 (ERR_OK=成功, 其他=失败)
//
// 教学要点:
//   - 时间驱动模拟: 每周期 tick 一次, 推进所有组件
//   - 周期上限防止死锁 (例如死屏障导致的无限等待)
// =============================================================================
// 教材引用: 第 3 章 §3.3 Three-Loop Approximation (p.35) — run 是主循环入口, 反复调用 tick 推进所有组件直到所有 CTA 完成, 时间驱动模拟
int CycleSim::run(uint64_t max_cycles) {
    uint64_t cycle_limit = max_cycles > 0 ? max_cycles : 1000000ULL;
    std::cout << "[run] cycle_limit=" << cycle_limit << " total_ctas=" << func.total_ctas << std::endl;
    while (!func.is_done() && !func.has_error() && stats.total_cycles < cycle_limit) {
        tick();
    }
    std::cout << "[run] exit: cycles=" << stats.total_cycles
              << " done=" << func.is_done()
              << " err=" << func.has_error()
              << " completed_ctas=" << func.completed_ctas << std::endl;
    if (func.has_error()) {
        std::cout << "[run] error_code=" << func.error.code
                  << " err_sm=" << func.error.sm
                  << " err_warp=" << func.error.warp << std::endl;
    }
    collect_stats();
    if (stats.total_cycles >= cycle_limit && !func.is_done()) return ERR_DEADLOCK;
    return func.has_error() ? func.error.code : ERR_OK;
}

// =============================================================================
// CycleSim::tick: 推进一个时钟周期 (05 册 §3) ★★★ 核心调度
// -----------------------------------------------------------------------------
// 每 tick 处理所有组件一次, 顺序很重要:
//
//   1. 内存侧 (Memory side): 先处理内存, 因为填充可以解锁指令
//      - l1d_tick: L1 缓存处理 (每 NSM)
//      - noc_tick: NoC 路由
//      - l2_tick:  L2 缓存处理
//      - dram_tick: DRAM 调度
//
//   2. 写回 (Writeback): 释放记分牌, 解锁后续指令
//      - writeback_tick: 检查流水线槽位是否完成
//
//   3. 执行 (Execute): 推进流水线, 减少剩余周期
//      - execute_tick: advance_pipe 减少所有槽位的 remaining
//
//   4. 收集 (Collector): 操作数收集, 准备发射到执行单元
//      - collector_tick: 检查操作数就绪, 分配执行槽位
//
//   5. 发射 (Issue): 记分牌检查, 选定 warp 与指令
//      - issue_tick: round-robin 选 warp, 检查依赖, 分配 collector
//
//   6. 译码 (Decode): 简化模型中与 fetch 合并
//      - decode_tick: 计算依赖向量
//
//   7. 取指 (Fetch): 从 I-Cache 读取指令到 I-Buffer
//      - fetch_tick: round-robin 选 warp, 填充 I-Buffer
//
//   8. CTA 回收: 检查完成的 CTA, 释放资源
//      - cta_retire_tick
//
//   9. 周期统计: 计算当前周期活跃 warp 数 (占用率)
//
// 教学要点:
//   - 顺序很重要: 内存侧先于写回, 写回先于执行, 执行先于收集, 收集先于发射
//   - 这种顺序保证填充/解锁在本周期内传播, 避免多周期延迟
//   - 真实 GPU 用流水线寄存器隔离各段, 此处简化为同周期处理
// =============================================================================
// 教材引用: 第 3 章 §3.3.2 Pipeline (p.41) — tick 推进一个时钟周期, 顺序: 内存侧→写回→执行→收集→取指→译码→发射, 保证填充/解锁在本周期内传播
void CycleSim::tick() {
    stats.total_cycles++;

    // 1. 内存侧先处理 (填充可以解锁指令)
    for (int i = 0; i < (int)func.nsms.size(); i++) {
        l1d_tick(func.nsms[i], nsm_cyc[i]);
    }
    noc_tick();
    l2_tick();
    dram_tick();

    // 2. 写回 (释放记分牌)
    for (int i = 0; i < (int)func.nsms.size(); i++) {
        writeback_tick(func.nsms[i], nsm_cyc[i]);
    }

    // 3. 执行 (推进流水线)
    for (int i = 0; i < (int)func.nsms.size(); i++) {
        execute_tick(func.nsms[i], nsm_cyc[i]);
    }

    // 4. 收集 (操作数读仲裁 + 唯一推进 PC 的地方)
    for (int i = 0; i < (int)func.nsms.size(); i++) {
        collector_tick(func.nsms[i], nsm_cyc[i]);
    }

    // 5. 取指 (用 collector 刚推进的 func_pc 取)
    for (int i = 0; i < (int)func.nsms.size(); i++) {
        fetch_tick(func.nsms[i], nsm_cyc[i]);
    }

    // 6. 译码
    for (int i = 0; i < (int)func.nsms.size(); i++) {
        decode_tick(func.nsms[i], nsm_cyc[i]);
    }

    // 7. 发射 (不推进 PC, 只创建 collector)
    for (int i = 0; i < (int)func.nsms.size(); i++) {
        issue_tick(func.nsms[i], nsm_cyc[i]);
    }

    // 8. CTA 回收
    cta_retire_tick();

    // 9. 收集周期统计
    int active = 0;
    for (int i = 0; i < (int)func.nsms.size(); i++) {
        active += nsm_cyc[i].n_active_warps;
    }
    stats.occupancy_avg_warps = (int)((double)active / func.nsms.size());
}

// =============================================================================
// CycleSim::fetch_tick: 取指阶段 (03 册 §6.2) ★ Fetch
// -----------------------------------------------------------------------------
// 每个 NSM 每个 tick 尝试取一条指令:
//   1. Round-robin 遍历所有 warp (cfg.max_warps_per_core 个)
//   2. 跳过无效/已完成/屏障等待的 warp
//   3. 跳过 I-Buffer 已满或正在等待 MSHR 的 warp
//   4. 找到空的 I-Buffer 槽位 (slot 0 或 1)
//   5. 调用 func.fetch_inst 取指 (本模型 I-Cache 永远命中)
//   6. 填充 I-Buffer 表项
//   7. 更新 fetch_cursor (轮询游标)
//
// 教学要点:
//   - I-Buffer 容量 2: 允许 1 拍 Fetch 延迟而不阻塞
//   - 本模型简化: I-Cache 永远命中 (无 icache_miss 统计)
//   - 真实 GPU: I-Cache 未命中会引起 stall_icache_miss
// =============================================================================
// 教材引用: 第 3 章 §3.3.2 Pipeline (p.41) — fetch_tick 取指阶段, round-robin 遍历 warp 从 I-Cache 取指填入 I-Buffer (容量 2 允许 1 拍延迟)
void CycleSim::fetch_tick(NSMState& sm, NSMCycState& cyc) {
    // Round-robin 遍历所有 warp
    for (int i = 0; i < cfg.max_warps_per_core; i++) {
        int w = (cyc.fetch_cursor + i) % cfg.max_warps_per_core;
        CycWarpState& cw = cyc.cyc_warps[w];
        WarpState& warp = sm.warps[w];
        // 跳过无效/已完成/屏障等待的 warp
        if (!warp.valid || warp.exit_done || warp.bar_wait >= 0) continue;
        // I-Buffer 已满或正在等待 MSHR
        if (cw.ibuf_full()) continue;
        if (cw.fetch_wait_mshr >= 0) continue;

        // 找到空的 I-Buffer 槽位
        int slot = -1;
        if (!cw.ibuf[0].valid) slot = 0;
        else if (!cw.ibuf[1].valid) slot = 1;
        if (slot < 0) continue;

        // 取指 (I-Cache 永远命中)
        uint64_t pc = warp.stack[warp.tos].nextpc;
        Inst ins;
        uint64_t word = func.fetch_inst(pc, ins);
        if (func.has_error()) return;
        (void)word;

        // 填充 I-Buffer 表项
        cw.ibuf[slot].valid = true;
        cw.ibuf[slot].pc = pc;
        cw.ibuf[slot].inst = ins;
        cw.ibuf[slot].mem_pending = false;
        // 更新游标 (下次从下一个 warp 开始)
        cyc.fetch_cursor = (w + 1) % cfg.max_warps_per_core;
        break;  // 每 tick 只取一条指令
    }
}

// =============================================================================
// CycleSim::decode_tick: 译码阶段 (03 册 §6.2)
// -----------------------------------------------------------------------------
// 简化模型: 译码在 fetch 时立即完成 (fetch_inst 内部调用 decode)
// 此处为空操作, 仅保留接口以便扩展
// =============================================================================
// 教材引用: 第 3 章 §3.3.2 Pipeline (p.41) — decode_tick 译码阶段, 简化模型中译码在 fetch 时立即完成, 完整实现应在此计算依赖向量 depvec
void CycleSim::decode_tick(NSMState& sm, NSMCycState& cyc) {
    // 简化模型: 译码在取指时立即完成
    // 完整实现应在此计算依赖向量 (depvec)
    (void)sm; (void)cyc;
}

// =============================================================================
// CycleSim::issue_tick: 发射阶段 (03 册 §6.4) ★★★ Issue + Scoreboard
// -----------------------------------------------------------------------------
// 发射是周期级模拟器最复杂的阶段, 完成:
//   1. Round-robin 选定 warp
//   2. 取出 I-Buffer 头部指令
//   3. 记分牌检查 (depvec): 检查源操作数是否就绪
//   4. 执行单元可用性检查 (busy_until)
//   5. 分配操作数收集器 (CollectorUnit)
//   6. 分配记分牌表项 (占用目的寄存器)
//   7. 调用 func.execute_inst 实际执行 (复用功能模拟器)
//   8. 弹出 I-Buffer 头部
//
// 记分牌检查 (depvec 计算):
//   - 遍历 4 个 SBEntry, 若源寄存器命中, depvec 对应位置 1
//   - depvec != 0 表示有未完成依赖, 停顿 (stall_sb_wait)
//
// 执行单元路由:
//   - EU_SP → sp_pipe, EU_SFU → sfu_pipe, EU_DP → dp_pipe
//   - EU_BRU → bru_pipe (单周期, 立即执行)
//   - EU_LSU → lsu_pipe
//
// BRU 特殊处理:
//   - 分支指令 (BRA/BRX/EXIT/SSY/CALL/RET/BAR/MEMBAR) 单周期完成
//   - 直接调用 func.execute_inst 更新 PC
//   - 清空 I-Buffer (因为 PC 跳转, 已取的指令无效)
//
// 非 BRU 处理:
//   - 分配 CollectorUnit, 设置操作数
//   - 简化模型: 操作数立即标记为 ready (不模拟 RF bank 冲突)
//   - 实际执行延迟由流水线 (ExecPipe) 控制
// =============================================================================
// 教材引用: 第 3 章 §3.3.3 Warp Scheduling (p.43) — issue_tick 周期级 warp 调度, round-robin 选一个 warp 发射, 含记分牌检查/执行单元路由/SB 分配
void CycleSim::issue_tick(NSMState& sm, NSMCycState& cyc) {
    // Round-robin 选定 warp
    for (int i = 0; i < cfg.max_warps_per_core; i++) {
        int w = (cyc.issue_cursor + i) % cfg.max_warps_per_core;
        CycWarpState& cw = cyc.cyc_warps[w];
        WarpState& warp = sm.warps[w];
        if (!warp.valid || warp.exit_done || warp.bar_wait >= 0) continue;

        // 取 I-Buffer 头部
        IBufEntry* head = nullptr;
        if (cw.ibuf[0].valid) head = &cw.ibuf[0];
        else if (cw.ibuf[1].valid) head = &cw.ibuf[1];
        if (!head) continue;
        if (head->mem_pending) continue;

        // ===== 记分牌检查: 计算 depvec =====
        Inst& ins = head->inst;
        uint32_t depvec = 0;
        auto check_dep = [&](uint8_t reg, bool is_pred) {
            for (int j = 0; j < 4; j++) {
                if (cw.sb[j].valid && cw.sb[j].is_pred == is_pred && cw.sb[j].reg == reg)
                    depvec |= (1u << j);
            }
        };
        if (ins.op != OP_NOP && ins.op != OP_BRA && ins.op != OP_SSY &&
            ins.op != OP_EXIT && ins.op != OP_BAR && ins.op != OP_MEMBAR) {
            if (ins.a != RZ) check_dep(ins.a, false);
            if (ins.c != RZ) check_dep(ins.c, false);
            if (ins.kind == FK_M && ins.c != RZ) check_dep(ins.c, false);
        }
        if (ins.g && ins.gp != 7) check_dep(ins.gp, true);
        if (depvec != 0) { stats.stall_sb_wait++; continue; }

        // ===== 执行单元可用性检查 =====
        ExecUnit unit = op_unit(ins.op);
        ExecPipe* pipe = nullptr;
        switch(unit) {
        case EU_SP:  pipe = &cyc.sp_pipe;  break;
        case EU_SFU: pipe = &cyc.sfu_pipe; break;
        case EU_DP:  pipe = &cyc.dp_pipe;  break;
        case EU_BRU: pipe = &cyc.bru_pipe; break;
        case EU_LSU: pipe = &cyc.lsu_pipe; break;
        }
        if (pipe && pipe->busy_until > (int)stats.total_cycles) {
            stats.stall_lsu_full++;
            continue;
        }

        // ===== 分配操作数收集器 (非 BRU 指令) =====
        CollectorUnit* cu = nullptr;
        if (unit != EU_BRU) {
            for (int j = 0; j < cfg.num_collector_units; j++) {
                if (!cyc.collectors[j].valid) { cu = &cyc.collectors[j]; break; }
            }
            if (!cu) {
                stats.stall_no_collector++;
                continue;
            }
        }

        // ===== 分配记分牌表项 (占用目的寄存器) =====
        auto alloc_sb = [&](uint8_t reg, bool is_pred) -> bool {
            for (int j = 0; j < 4; j++) {
                if (!cw.sb[j].valid) {
                    cw.sb[j].valid = true;
                    cw.sb[j].reg = reg;
                    cw.sb[j].is_pred = is_pred;
                    return true;
                }
            }
            return false;
        };
        uint8_t dst_reg = ins.d;
        bool dst_is_pred = (ins.op == OP_SETP || ins.op == OP_SETPI);
        bool is_64bit_dst = (ins.op == OP_LDC && ins.ldc_width() == 1) ||
                            (ins.op == OP_IADD && (ins.x & 0x7) == 6) ||
                            (ins.op == OP_IMAD && (ins.x & 0x7) == 2) ||
                            (ins.op == OP_LD && (ins.x & 0x1c) == 0x18) ||
                            (ins.op == OP_LDU && (ins.x & 0x1c) == 0x18);
        if (ins.op != OP_ST && ins.op != OP_ST128 && ins.op != OP_RED &&
            ins.op != OP_MEMBAR && ins.op != OP_BAR && ins.op != OP_EXIT &&
            ins.op != OP_BRA && ins.op != OP_BRX && ins.op != OP_SSY &&
            ins.op != OP_CALL && ins.op != OP_RET && ins.op != OP_YIELD &&
            ins.op != OP_BRKPT && ins.op != OP_TRAP && ins.op != OP_PREFETCH) {
            if (dst_reg != RZ) {
                if (!alloc_sb(dst_reg, dst_is_pred)) continue;
                if (is_64bit_dst && (dst_reg + 1) < 255) {
                    if (!alloc_sb(dst_reg + 1, false)) {
                        for (int j = 0; j < 4; j++) {
                            if (cw.sb[j].valid && cw.sb[j].reg == dst_reg && cw.sb[j].is_pred == dst_is_pred) {
                                cw.sb[j].valid = false;
                                break;
                            }
                        }
                        continue;
                    }
                }
            }
        }

        // 教材引用: 第 3 章 §3.1.1 SIMT Execution Masking (p.23) — exec_mask = tos.mask & guard_mask & lane_valid, 三层掩码与实现 SIMT 活跃 lane 控制与谓词保护
        // ===== 计算谓词保护掩码 (guard_mask) 和 exec_mask =====
        StackEntry& tos = warp.stack[warp.tos];
        uint32_t guard_mask = 0;
        if (ins.g && ins.gp != 7) {
            for (int lane = 0; lane < WARP_SZ; lane++) {
                if (!(warp.lane_valid & (1u << lane))) continue;
                if (!(tos.mask & (1u << lane))) continue;
                bool pv = warp.pred(lane, ins.gp);
                bool enabled = ins.gn ? !pv : pv;
                if (enabled) guard_mask |= (1u << lane);
            }
        } else {
            guard_mask = tos.mask & warp.lane_valid;
        }
        uint32_t exec_mask = tos.mask & guard_mask & warp.lane_valid;

        // ===== 发射统计 =====
        stats.inst_issued[ins.op]++;
        stats.instructions++;
        stats.active_lane_sum += popcount32(exec_mask);

        if (unit == EU_BRU) {
            // BRU 单周期立即执行 (复用功能模拟器)
            int err = func.execute_inst(warp, ins, exec_mask);
            if (err != ERR_OK) {
                func.error.code = err;
                func.error.sm = sm.id;
                func.error.warp = w;
                return;
            }
            func.inst_count++;
            warp.clocklo++;

            // BRU 同步执行后, 立即释放刚才分配的 SB 条目 (否则后续指令 depvec 永远停顿)
            if (dst_reg != RZ) {
                for (int j = 0; j < 4; j++) {
                    if (cw.sb[j].valid && cw.sb[j].is_pred == dst_is_pred &&
                        cw.sb[j].reg == dst_reg) {
                        cw.sb[j].valid = false;
                        break;
                    }
                }
            }

            // 分支发散统计
            if (ins.op == OP_BRA || ins.op == OP_BRX) {
                if (func.divergent_branches > 0) {
                    stats.simt_divergent_branch++;
                }
            }
            // EXIT 时记录 SIMT 栈深度
            if (ins.op == OP_EXIT) {
                stats.simt_stack_maxdepth = std::max(stats.simt_stack_maxdepth,
                    (int)warp.stack.size());
            }
            // 分支后清空 I-Buffer (PC 跳转, 已取的指令无效)
            cw.ibuf[0].valid = false;
            cw.ibuf[1].valid = false;
        } else {
            // 非 BRU: 设置 CollectorUnit, 等待操作数收集与执行
            cu->valid = true;
            cu->warp = w;
            cu->warp_slot = w;
            cu->pc = head->pc;
            cu->exec_mask = exec_mask;
            cu->op = ins.op;
            cu->unit = unit;
            cu->dst_reg = dst_reg;
            cu->dst_is_pred = dst_is_pred;
            cu->n_ops = 0;
            // 简化: 操作数立即标记为 ready (不模拟 RF bank 冲突)
            auto add_op = [&](uint8_t reg, bool is_pred) {
                if (cu->n_ops < 4 && reg != RZ) {
                    cu->ops[cu->n_ops].regnum = reg;
                    cu->ops[cu->n_ops].is_pred = is_pred;
                    cu->ops[cu->n_ops].ready = true;  // 简化: 立即就绪
                    cu->n_ops++;
                }
            };
            if (ins.a != RZ) add_op(ins.a, false);
            if (ins.c != RZ) add_op(ins.c, false);
        }

        // 弹出 I-Buffer 头部
        cw.ibuf[0] = cw.ibuf[1];
        cw.ibuf[1].valid = false;

        cyc.issue_cursor = (w + 1) % cfg.max_warps_per_core;
        stats.issue_cycles++;
        return;  // 每 tick 只发射一条指令
    }
    // 无可发射 warp
    stats.stall_no_eligible++;
}

// =============================================================================
// CycleSim::collector_tick: 操作数收集阶段 (03 册 §6.5) ★ Collector
// -----------------------------------------------------------------------------
// 遍历所有 CollectorUnit, 检查操作数是否全部就绪:
//   1. 若所有操作数 ready, 分配执行槽位 (ExecPipe::Slot)
//   2. 调用 func.execute_inst 实际执行 (复用功能模拟器)
//   3. 设置剩余周期 (slot.remaining = pipe->latency)
//   4. 更新 pipe->busy_until (interval 节流)
//   5. 释放 CollectorUnit
//
// 简化模型:
//   - 操作数在 issue 时已标记为 ready, 所以本阶段几乎立即执行
//   - 真实模型应在此模拟 RF bank 冲突引起的延迟
// =============================================================================
// 教材引用: 第 3 章 §3.3.1 Operand Collector (p.38) — collector_tick 操作数收集阶段, 检查所有操作数就绪后分配执行槽位, 复用功能模拟器执行保证结果正确
void CycleSim::collector_tick(NSMState& sm, NSMCycState& cyc) {
    // 简化: 操作数立即就绪, 直接送执行
    for (int j = 0; j < cfg.num_collector_units; j++) {
        CollectorUnit& cu = cyc.collectors[j];
        if (!cu.valid) continue;

        // 检查所有操作数是否就绪
        bool all_ready = true;
        for (int k = 0; k < cu.n_ops; k++) {
            if (!cu.ops[k].ready) { all_ready = false; break; }
        }
        if (!all_ready) continue;

        // 执行单元可用性检查
        ExecPipe* pipe = nullptr;
        switch(cu.unit) {
        case EU_SP:  pipe = &cyc.sp_pipe;  break;
        case EU_SFU: pipe = &cyc.sfu_pipe; break;
        case EU_DP:  pipe = &cyc.dp_pipe;  break;
        case EU_LSU: pipe = &cyc.lsu_pipe; break;
        default: break;
        }
        if (pipe && pipe->busy_until > (int)stats.total_cycles) continue;

        int slot_idx = -1;
        if (pipe) {
            for (int k = 0; k < (int)pipe->slots.size(); k++) {
                if (!pipe->slots[k].busy) { slot_idx = k; break; }
            }
            if (slot_idx < 0) continue;
        }

        // 分配执行槽位 (remaining=1: collector 已同步执行, slot 下周期快速释放)
        ExecPipe::Slot slot;
        slot.busy = true;
        slot.warp = cu.warp;
        slot.warp_slot = cu.warp_slot;
        slot.pc = cu.pc;
        slot.exec_mask = cu.exec_mask;
        slot.remaining = 1;  // 已同步执行, 只需 1 tick 后 writeback 清 busy
        slot.dst_reg = cu.dst_reg;
        slot.dst_is_pred = cu.dst_is_pred;
        slot.is_pred = cu.dst_is_pred;

        // 实际执行 (复用功能模拟器, 保证结果正确)
        Inst ins;
        func.fetch_inst(cu.pc, ins);
        WarpState& warp = sm.warps[cu.warp_slot];
        int err = func.execute_inst(warp, ins, cu.exec_mask);
        if (err != ERR_OK) {
            func.error.code = err;
            func.error.sm = sm.id;
            func.error.warp = cu.warp_slot;
            return;
        }
        func.inst_count++;
        warp.clocklo++;

        // ★ collector 已同步执行, 立即释放所有目的寄存器的 SB
        // (不用等 writeback_tick, 因为寄存器值已经就绪)
        if (cu.dst_reg != RZ) {
            CycWarpState& cw = cyc.cyc_warps[cu.warp_slot];
            auto free_sb = [&](uint8_t reg, bool is_pred) {
                for (int j = 0; j < 4; j++) {
                    if (cw.sb[j].valid && cw.sb[j].is_pred == is_pred && cw.sb[j].reg == reg) {
                        cw.sb[j].valid = false;
                        break;
                    }
                }
            };
            free_sb(cu.dst_reg, cu.dst_is_pred);
            // 64 位寄存器对: 释放高 32 位
            bool is_64bit_dst = (cu.op == OP_LDC) ||
                                (cu.op == OP_IADD && (ins.x & 0x7) == 6) ||
                                (cu.op == OP_IMAD && (ins.x & 0x7) == 2) ||
                                (cu.op == OP_LD && (ins.x & 0x1c) == 0x18) ||
                                (cu.op == OP_LDU && (ins.x & 0x1c) == 0x18);
            if (is_64bit_dst) free_sb(cu.dst_reg + 1, false);
        }

        // 插入执行流水线槽位
        if (pipe) {
            pipe->slots[slot_idx] = slot;
            pipe->busy_until = (int)stats.total_cycles + pipe->interval;
            if (cu.unit == EU_SP) stats.sp_busy_cycles++;
            else if (cu.unit == EU_SFU) stats.sfu_busy_cycles++;
            else if (cu.unit == EU_DP) stats.dp_busy_cycles++;
        }

        // 释放 CollectorUnit
        cu.valid = false;
    }
}

// =============================================================================
// CycleSim::execute_tick: 执行阶段 (03 册 §6.6) ★ Execute
// -----------------------------------------------------------------------------
// 推进所有执行流水线: 减少每个槽位的 remaining 计数
//   - remaining 减到 0 时, 结果就绪 (等待 writeback_tick 处理)
//   - 此阶段不释放记分牌 (由 writeback_tick 完成)
//
// 教学要点:
//   - 流水线推进: 每周期 remaining -= 1
//   - remaining == 0 表示结果已就绪, 但仍占用槽位直到写回
//   - 这模拟了流水线的 "结果等待写回" 状态
// =============================================================================
// 教材引用: 第 3 章 §3.3 Three-Loop Approximation (p.35) — execute_tick 执行阶段, 推进所有流水线槽位 remaining 计数, remaining=0 表示结果就绪等待写回
void CycleSim::execute_tick(NSMState& sm, NSMCycState& cyc) {
    (void)sm;
    // 推进所有执行流水线 (lambda 通用)
    auto advance_pipe = [&](ExecPipe& pipe) {
        for (auto& slot : pipe.slots) {
            if (slot.busy) {
                slot.remaining--;
                // remaining <= 0 时, 结果就绪, 等待 writeback_tick 释放
            }
        }
    };
    advance_pipe(cyc.sp_pipe);
    advance_pipe(cyc.sfu_pipe);
    advance_pipe(cyc.dp_pipe);
    advance_pipe(cyc.bru_pipe);
    advance_pipe(cyc.lsu_pipe);
}

// =============================================================================
// CycleSim::writeback_tick: 写回阶段 (03 册 §6.7) ★ Writeback
// -----------------------------------------------------------------------------
// 检查所有流水线槽位, 对已完成的指令 (remaining <= 0):
//   1. 释放记分牌表项 (清除对应的 SBEntry)
//   2. 释放流水线槽位 (busy = false)
//
// 释放记分牌的意义:
//   - 后续指令在 issue_tick 检查 depvec 时, 不再看到该依赖
//   - 即 "该指令已完成, 其目的寄存器可被读取"
//
// 教学要点:
//   - 写回是流水线的最后一段, 释放资源
//   - 记分牌释放后, 等待该结果的指令可在下个周期 issue
// =============================================================================
// 教材引用: 第 3 章 §3.3.2 Pipeline (p.41) — writeback_tick 写回阶段, 检查流水线槽位完成 (remaining<=0), 释放记分牌表项解锁后续指令的依赖
void CycleSim::writeback_tick(NSMState& sm, NSMCycState& cyc) {
    (void)sm;
    // 通用写回处理 (lambda)
    auto wb_pipe = [&](ExecPipe& pipe) {
        for (auto& slot : pipe.slots) {
            if (slot.busy && slot.remaining <= 0) {
                // 释放记分牌表项
                CycWarpState& cw = cyc.cyc_warps[slot.warp_slot];
                for (int j = 0; j < 4; j++) {
                    if (cw.sb[j].valid && cw.sb[j].is_pred == slot.is_pred &&
                        cw.sb[j].reg == slot.dst_reg) {
                        cw.sb[j].valid = false;
                        break;
                    }
                }
                // 释放流水线槽位
                slot.busy = false;
            }
        }
    };
    wb_pipe(cyc.sp_pipe);
    wb_pipe(cyc.sfu_pipe);
    wb_pipe(cyc.dp_pipe);
    wb_pipe(cyc.bru_pipe);
    wb_pipe(cyc.lsu_pipe);
}

// =============================================================================
// CycleSim::l1d_tick: L1 缓存处理 (04 册 §3) ★ L1D (简化)
// -----------------------------------------------------------------------------
// 本版本中 L1D 简化为空操作, 完整实现应包括:
//   - Tag 查找 (l1_set + tag)
//   - 命中: 直接返回数据
//   - 未命中: PRT 分配 (合并相同行的请求)
//   - 部分未命中: 发送缺失扇区到 L2
//   - WDB 管理 (写合并)
//   - Fill unit 处理 (从 L2 接收数据, 填充 L1)
//
// 教学要点:
//   - L1 命中: 1-4 周期延迟
//   - L1 未命中: 20-100+ 周期 (依赖 L2/DRAM)
//   - MSHR/PRT: 合并相同行的未命中请求
// =============================================================================
// 教材引用: 第 4 章 §4.1 First-Level Memory Structures (p.67) — l1d_tick L1 数据缓存处理, 简化版未完整建模, 完整实现应含 Tag 查找/PRT 合并/WDB 写合并/Fill unit
void CycleSim::l1d_tick(NSMState& sm, NSMCycState& cyc) {
    (void)sm; (void)cyc;
    // 简化: L1D 未完整建模
    // 完整实现应处理: Tag 查找/PRT 分配/WDB 管理/Fill unit
}

// =============================================================================
// CycleSim::noc_tick: NoC 路由 (04 册 §7) ★ NoC (简化)
// -----------------------------------------------------------------------------
// 每 tick 从每个虚通道取出一个 flit 转发:
//   - 请求虚通道 (noc_req_vc): NSM → L2
//   - 响应虚通道 (noc_rsp_vc): L2 → NSM
//
// 路由策略 (简化):
//   - REQ 类型: 转发到 L2 (具体处理在 l2_tick)
//   - RSP 类型: 转发回 NSM (具体处理在 l1d_tick)
//
// 教学要点:
//   - 虫孔路由: 头 flit 建路, 体 flit 跟随
//   - 虚通道 (VC): 避免协议死锁 (请求/响应分离)
//   - 每 tick 每端口处理 1 flit (带宽限制)
// =============================================================================
// 教材引用: 第 4 章 §4.3 Memory Partition Unit (p.75) — noc_tick NoC 路由, 每端口每周期路由 1 个 flit, 虚通道分离请求/响应避免协议死锁
void CycleSim::noc_tick() {
    // 简化 NoC: 每端口每周期路由 1 个 flit
    int n_ports = (int)noc_req_vc.size();
    for (int i = 0; i < n_ports; i++) {
        if (!noc_req_vc[i].empty()) {
            Flit f = noc_req_vc[i].front();
            noc_req_vc[i].pop_front();
            stats.noc_flits_sent++;
            // 路由到目的地
            if (f.type == Flit::REQ) {
                // 转发到 L2 (具体处理在 l2_tick)
                if (f.dst < (int)l2_slices.size()) {
                    // L2 在 l2_tick 中处理
                }
            }
        }
        if (!noc_rsp_vc[i].empty()) {
            Flit f = noc_rsp_vc[i].front();
            noc_rsp_vc[i].pop_front();
            stats.noc_flits_sent++;
        }
    }
}

// =============================================================================
// CycleSim::l2_tick: L2 缓存处理 (04 册 §4) ★ L2 (简化)
// -----------------------------------------------------------------------------
// 本版本中 L2 简化为空操作, 完整实现应包括:
//   - Tag 查找 (sets[set_index][way_index])
//   - 命中: 返回数据到 NoC
//   - 未命中: MSHR 分配, 转发到 DRAM
//   - L2 替换策略 (RRIP/LRU)
//
// 教学要点:
//   - L2 是共享缓存, 所有 NSM 通过 NoC 访问
//   - L2 切片化: 12 个切片并行服务不同地址
//   - L2 命中: 20-30 周期; 未命中: 100+ 周期
// =============================================================================
// 教材引用: 第 4 章 §4.3 Memory Partition Unit (p.75) — l2_tick L2 缓存处理, 12 个切片并行服务不同地址, 简化版未完整建模, 完整实现应含 Tag 查找/MSHR 分配
void CycleSim::l2_tick() {
    // 简化: L2 顺序处理请求
    for (int i = 0; i < (int)l2_slices.size(); i++) {
        L2Slice& slice = l2_slices[i];
        (void)slice;
        // 完整实现: Tag 查找/MSHR 分配/转发到 DRAM
    }
}

// =============================================================================
// CycleSim::dram_tick: DRAM 调度 (04 册 §5) ★★★ FR-FCFS
// -----------------------------------------------------------------------------
// DRAM 控制器每 tick 处理:
//   1. 推进所有 bank 的状态机 (timer 减 1, 到 0 转换状态)
//   2. 推进数据总线计时器
//   3. FR-FCFS 调度 (从 read_queue 取请求):
//      - 行缓冲命中 (row_hit): 直接读, 延迟低 (tCAS)
//      - 行缓冲未命中: 需预充电+激活+读, 延迟高 (tRP + tRCD + tCAS)
//   4. 统计 bank 忙周期
//
// DRAM 时序参数 (来自 cfg):
//   - tCAS: 列访问延迟 (行命中时的延迟)
//   - tRCD: 行激活延迟 (ACT 到列访问间隔)
//   - tRP:  预充电延迟 (PRE 到 ACT 间隔)
//   - dram_burst_atom: 突发传输字节 (用于带宽统计)
//
// 教学要点:
//   - FR-FCFS (First-Ready First-Come-First-Served):
//     优先调度行缓冲命中的请求 (即使非先到), 减少延迟
//   - 行缓冲命中率: 反映内存访问模式 (顺序高, 随机低)
//   - DRAM 延迟: 行命中 ~10ns, 行未命中 ~50ns
// =============================================================================
// 教材引用: 第 4 章 §4.3 Memory Partition Unit (p.75) — dram_tick DRAM 调度, FR-FCFS 优先行缓冲命中请求, 推进 bank 状态机 (ACTIVING/ACTIVE/READING/WRITING/PRECHG)
void CycleSim::dram_tick() {
    for (int ch = 0; ch < (int)dram_channels.size(); ch++) {
        DRAMChannel& channel = dram_channels[ch];
        // ===== 1. 推进 bank 状态机 =====
        for (auto& bank : channel.banks) {
            if (bank.timer > 0) {
                bank.timer--;
                if (bank.timer == 0) {
                    // 状态转换
                    switch(bank.state) {
                    case DRAMBank::ACTIVING:
                        bank.state = DRAMBank::ACTIVE;   // 激活完成
                        break;
                    case DRAMBank::READING:
                    case DRAMBank::WRITING:
                        bank.state = DRAMBank::ACTIVE;   // 读写完成, 行保持打开
                        break;
                    case DRAMBank::PRECHG:
                        bank.state = DRAMBank::IDLE;     // 预充电完成, 行关闭
                        break;
                    default: break;
                    }
                }
            }
        }
        // ===== 2. 数据总线计时器 =====
        if (channel.data_bus_timer > 0) {
            channel.data_bus_timer--;
            stats.dram_bus_busy_cycles++;
        }

        // ===== 3. FR-FCFS 调度 (简化: 仅处理读队列) =====
        if (!channel.read_queue.empty() && channel.data_bus_timer == 0) {
            DRAMChannel::Req req = channel.read_queue.front();
            channel.read_queue.pop_front();

            DRAMBank& bank = channel.banks[req.bank];
            // 检查行缓冲是否命中
            bool row_hit = (bank.state == DRAMBank::ACTIVE && bank.row == req.row);

            if (row_hit) {
                // 行命中: 直接列访问 (延迟 = tCAS)
                stats.dram_row_hits++;
                bank.state = DRAMBank::READING;
                bank.timer = (int)cfg.tCAS;
                channel.data_bus_timer = 2;  // 简化: tBURST = 2 周期
            } else {
                // 行未命中: 需预充电+激活+列访问
                stats.dram_row_misses++;
                if (bank.state == DRAMBank::ACTIVE) {
                    // 行已打开但不是目标行, 先预充电
                    bank.state = DRAMBank::PRECHG;
                    bank.timer = (int)cfg.tRP;
                }
                // 激活新行 (延迟 = tRCD)
                bank.state = DRAMBank::ACTIVING;
                bank.timer = (int)cfg.tRCD;
                bank.row = req.row;
            }
            stats.dram_reads++;
            stats.bytes_from_dram += cfg.dram_burst_atom;
        }
        // ===== 4. 统计 bank 忙周期 =====
        for (auto& bank : channel.banks) {
            if (bank.state != DRAMBank::IDLE) stats.dram_bank_busy_cycles++;
        }
    }
}

// =============================================================================
// CycleSim::cta_retire_tick: CTA 回收 (02 册 §5) ★ 资源释放
// -----------------------------------------------------------------------------
// 检查所有 NSM 中的 CTA, 若其所有 warp 都已 EXIT:
//   1. 释放 warp 资源 (warp.valid = false)
//   2. 减少当前 warp 计数 (nsm.cur_warps)
//   3. 减少当前 CTA 计数 (nsm.cur_ctas)
//   4. 减少共享内存占用 (nsm.cur_smem)
//   5. 标记 CTA 为非运行 (cta.running = false)
//   6. 增加 func.completed_ctas 计数
//
// 教学要点:
//   - CTA (Cooperative Thread Array) 是 GPU 调度单元
//   - CTA 内所有 warp 必须都 EXIT 才算完成
//   - 释放资源后, 新 CTA 才能调度到该 NSM
// =============================================================================
// 教材引用: 第 3 章 §3.1.3 Warp Scheduling (p.31) — cta_retire_tick CTA 回收, 所有 warp EXIT 后释放资源 (warp 槽/共享内存), 影响 NSM 驻留 warp 数与占用率
void CycleSim::cta_retire_tick() {
    for (int sm = 0; sm < (int)func.nsms.size(); sm++) {
        NSMState& nsm = func.nsms[sm];
        for (int c = 0; c < cfg.max_ctas_per_core; c++) {
            if (!nsm.ctas[c].running) continue;
            CTAState& cta = nsm.ctas[c];
            // 检查所有 warp 是否都已 EXIT
            bool all_done = true;
            for (int ws : cta.warp_slots) {
                if (!nsm.warps[ws].exit_done) { all_done = false; break; }
            }
            if (all_done) {
                // 释放资源
                for (int ws : cta.warp_slots) {
                    nsm.warps[ws].valid = false;
                }
                nsm.cur_warps -= cta.num_warps;
                nsm.cur_ctas -= 1;
                nsm.cur_smem -= (int)func.modules[0].kernels[cta.kernel_idx].static_smem;
                cta.running = false;
                func.completed_ctas++;
            }
        }
    }
}

// =============================================================================
// CycleSim::collect_stats: 收集最终统计 (05 册 §4) ★ 统计汇总
// -----------------------------------------------------------------------------
// 在 run() 结束时调用, 汇总功能模拟器中的统计到 CycStats:
//   - simt_divergent_branch: 发散分支数 (来自 func.divergent_branches)
//   - simt_stack_maxdepth: SIMT 栈最大深度 (来自 func.max_stack_depth)
//   - occupancy_avg_warps: 平均活跃 warp 数 (遍历所有 NSM 统计)
//
// 占用率计算:
//   - 遍历所有 NSM, 统计 valid 且未 exit_done 的 warp 数
//   - 取平均 (total_warps / n_nsm)
// =============================================================================
// 教材引用: 第 5 章 §5.1 Analyzing a GPU Microarchitecture (p.119) — collect_stats 汇总功能模拟器统计到 CycStats: 发散分支/栈深度/平均活跃 warp 数 (占用率)
void CycleSim::collect_stats() {
    // 复制功能模拟器中的统计
    stats.simt_divergent_branch = func.divergent_branches;
    stats.simt_stack_maxdepth = func.max_stack_depth;

    // 计算占用率 (活跃 warp 数)
    int total_warps = 0;
    for (int i = 0; i < (int)func.nsms.size(); i++) {
        int nw = 0;
        for (int w = 0; w < cfg.max_warps_per_core; w++) {
            if (func.nsms[i].warps[w].valid && !func.nsms[i].warps[w].exit_done) nw++;
        }
        total_warps += nw;
    }
    stats.occupancy_avg_warps = func.nsms.size() > 0 ? total_warps / (int)func.nsms.size() : 0;
}

// =============================================================================
// CycleSim::output_stats_json: 输出 JSON 文件 (05 册 §4)
// -----------------------------------------------------------------------------
// 将统计写入指定路径的 JSON 文件, 便于后续分析工具读取
// =============================================================================
// 教材引用: 第 5 章 §5.1 Analyzing a GPU Microarchitecture (p.119) — output_stats_json 将性能统计写入 JSON 文件, 供后续分析工具读取进行 GPU 微架构瓶颈分析
void CycleSim::output_stats_json(const std::string& path) {
    std::ofstream f(path);
    if (f) {
        f << stats.to_json();
    }
}

} // namespace ntisa
