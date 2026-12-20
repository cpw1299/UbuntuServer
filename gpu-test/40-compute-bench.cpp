// 40-compute-bench.cpp —— GPU FP32 算力微基准 + 显存全盘读写校验（不依赖 PyTorch / 无需下载 memtest_vulkan）
// 编译：hipcc --offload-arch=gfx90c --offload-arch=gfx1101 -O3 -o compute-bench 40-compute-bench.cpp
// 用法：
//   ./compute-bench                  # 2048 阶 matmul x 5 次，报 FP32 TFLOPS
//   ./compute-bench 4096 10          # 指定阶数与迭代
//   ./compute-bench memtest 20       # 显存 2 轮全盘读写校验（参数单位 GB，7700XT 用 12）
//
// 判读：matmul 报 OK + TFLOPS；memtest 报 "错误 0 个" 才算显存通过。
#include <hip/hip_runtime.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>
#include <chrono>

#define TILE 16

__global__ void matmul_tiled(const float* __restrict__ A,
                             const float* __restrict__ B,
                             float* __restrict__ C, int N) {
    __shared__ float As[TILE][TILE];
    __shared__ float Bs[TILE][TILE];
    int tx = threadIdx.x, ty = threadIdx.y;
    int row = blockIdx.y * TILE + ty;
    int col = blockIdx.x * TILE + tx;
    float acc = 0.0f;
    for (int t = 0; t < N / TILE; ++t) {
        As[ty][tx] = A[row * N + (t * TILE + tx)];
        Bs[ty][tx] = B[(t * TILE + ty) * N + col];
        __syncthreads();
        for (int k = 0; k < TILE; ++k) acc += As[ty][k] * Bs[k][tx];
        __syncthreads();
    }
    C[row * N + col] = acc;
}

// ---------- 显存校验模式 ----------
__global__ void fill_pattern(unsigned long long* p, unsigned long long n,
                             unsigned long long seed, unsigned long long round) {
    unsigned long long i = blockIdx.x * (unsigned long long)blockDim.x + threadIdx.x;
    if (i >= n) return;
    p[i] = (i ^ seed ^ (round * 0xA5A5A5A5A5A5A5A5ull)) * 0x9E3779B97F4A7C15ull;
}

__global__ void check_pattern(unsigned long long* p, unsigned long long n,
                              unsigned long long seed, unsigned long long round,
                              unsigned int* errors, unsigned long long* first_bad) {
    unsigned long long i = blockIdx.x * (unsigned long long)blockDim.x + threadIdx.x;
    if (i >= n) return;
    unsigned long long expect = (i ^ seed ^ (round * 0xA5A5A5A5A5A5A5A5ull)) * 0x9E3779B97F4A7C15ull;
    if (p[i] != expect) {
        atomicAdd(errors, 1u);
        atomicMin(first_bad, i);
    }
}

int do_compute(int N, int iters) {
    hipDeviceProp_t prop;
    int dev = 0;
    if (hipGetDevice(&dev) != hipSuccess) { printf("[FAIL] 没有可用 HIP 设备\n"); return 1; }
    hipGetDeviceProperties(&prop, dev);
    printf("设备: %s\n", prop.name);
    printf("架构: %s  SM=%d  显存=%.2f GB\n", prop.gcnArchName, prop.multiProcessorCount,
           prop.totalGlobalMem / 1073741824.0);
    printf("矩阵: %dx%d  迭代: %d  精度: FP32\n", N, N, iters);

    size_t bytes = (size_t)N * N * sizeof(float);
    if ((size_t)bytes * 3 > prop.totalGlobalMem) {
        printf("[FAIL] 显存不够：%d 阶需要 %.1f GB，当前只有 %.1f GB\n",
               N, bytes * 3.0 / 1073741824.0, prop.totalGlobalMem / 1073741824.0);
        return 2;
    }
    float *dA = nullptr, *dB = nullptr, *dC = nullptr;
    if (hipMalloc(&dA, bytes) != hipSuccess || hipMalloc(&dB, bytes) != hipSuccess ||
        hipMalloc(&dC, bytes) != hipSuccess) { printf("[FAIL] 显存分配失败\n"); return 2; }

    std::vector<float> h(bytes / sizeof(float), 1.0f);
    hipMemcpy(dA, h.data(), bytes, hipMemcpyHostToDevice);
    hipMemcpy(dB, h.data(), bytes, hipMemcpyHostToDevice);
    std::vector<float> hc(16, 0.0f);

    dim3 block(TILE, TILE), grid(N / TILE, N / TILE);
    hipLaunchKernelGGL(matmul_tiled, grid, block, 0, 0, dA, dB, dC, N);
    if (hipDeviceSynchronize() != hipSuccess) { printf("[FAIL] kernel 启动失败（架构不匹配？）\n"); return 2; }

    auto t0 = std::chrono::high_resolution_clock::now();
    for (int i = 0; i < iters; ++i)
        hipLaunchKernelGGL(matmul_tiled, grid, block, 0, 0, dA, dB, dC, N);
    hipDeviceSynchronize();
    auto t1 = std::chrono::high_resolution_clock::now();
    double sec = std::chrono::duration<double>(t1 - t0).count();
    double tflops = 2.0 * N * N * N * (double)iters / sec / 1e12;

    hipMemcpy(hc.data(), dC, 16 * sizeof(float), hipMemcpyDeviceToHost);
    bool ok = true;
    for (int i = 0; i < 16; ++i) if (hc[i] != (float)N) ok = false;
    printf("耗时: %.4f s/iter   FP32 算力: %.2f TFLOPS   正确性: %s\n",
           sec / iters, tflops, ok ? "OK" : "FAIL(结果≠N)");

    hipFree(dA); hipFree(dB); hipFree(dC);
    return ok ? 0 : 3;
}

int do_memtest(double gb) {
    hipDeviceProp_t prop;
    int dev = 0;
    hipGetDevice(&dev);
    hipGetDeviceProperties(&prop, dev);
    unsigned long long want = (unsigned long long)(gb * 1024.0 * 1024.0 * 1024.0) / sizeof(unsigned long long);
    unsigned long long n = want;
    // 最多用可用显存的 90%
    unsigned long long cap = (unsigned long long)(prop.totalGlobalMem * 0.9) / sizeof(unsigned long long);
    if (n > cap) {
        n = cap;
        printf("[WARN] 申请 %.2f GB 超过可用，改为 %.2f GB\n", gb, (double)n * 8 / 1073741824.0);
    }
    printf("设备: %s (%s)  测试显存: %.2f GB（全盘 %llu 个字）\n",
           prop.name, prop.gcnArchName, (double)n * 8 / 1073741824.0, n);

    unsigned long long* d = nullptr;
    if (hipMalloc(&d, n * sizeof(unsigned long long)) != hipSuccess) {
        printf("[FAIL] 显存分配失败（可能被核显共享显存限制）\n");
        return 2;
    }
    unsigned int* dErr = nullptr;
    unsigned long long* dBad = nullptr;
    hipMalloc(&dErr, sizeof(unsigned int));
    hipMalloc(&dBad, sizeof(unsigned long long));
    unsigned int hErr = 0;
    unsigned long long hBad = ~0ull;
    const int block = 256;
    unsigned long long grid = (n + block - 1) / block;
    const unsigned long long seed = 0x1234567890ABCDEFull;
    int total_err = 0;

    for (int round = 1; round <= 2; ++round) {
        hErr = 0; hBad = ~0ull;
        hipMemset(dErr, 0, sizeof(unsigned int));
        hipMemcpy(dBad, &hBad, sizeof(unsigned long long), hipMemcpyHostToDevice);

        hipLaunchKernelGGL(fill_pattern, grid, block, 0, 0, d, n, seed, (unsigned long long)round);
        if (hipDeviceSynchronize() != hipSuccess) {
            printf("[FAIL] 第 %d 轮写入 kernel 失败（架构不匹配或掉卡）\n", round);
            return 2;
        }
        hipLaunchKernelGGL(check_pattern, grid, block, 0, 0, d, n, seed, (unsigned long long)round, dErr, dBad);
        if (hipDeviceSynchronize() != hipSuccess) {
            printf("[FAIL] 第 %d 轮校验 kernel 失败（掉卡/复位）\n", round);
            return 2;
        }
        hipMemcpy(&hErr, dErr, sizeof(unsigned int), hipMemcpyDeviceToHost);
        hipMemcpy(&hBad, dBad, sizeof(unsigned long long), hipMemcpyDeviceToHost);
        total_err += (int)hErr;
        printf("第 %d 轮：错误 %u 个%s\n", round, hErr,
               hErr ? "  ← 显存有问题" : "");
        if (hErr) printf("       首个错误位置：%llu (偏移 %.1f MB)\n", hBad,
                         (double)hBad * 8 / 1048576.0);
    }

    hipFree(d); hipFree(dErr); hipFree(dBad);
    printf("合计错误：%d 个 —— %s\n", total_err, total_err == 0 ? "PASS（显存通过）" : "FAIL（显存不合格，走退货）");
    return total_err == 0 ? 0 : 4;
}

int main(int argc, char** argv) {
    if (argc > 1 && strcmp(argv[1], "memtest") == 0) {
        double gb = (argc > 2) ? atof(argv[2]) : 2.0;
        return do_memtest(gb);
    }
    int N = (argc > 1) ? atoi(argv[1]) : 2048;
    int iters = (argc > 2) ? atoi(argv[2]) : 5;
    return do_compute(N, iters);
}
