// Times how long Metal needs to compile Honeybee's shaders, step by step. The shaders are made from
// invented settings.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <fstream>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

using Clock = std::chrono::steady_clock;
static double Ms(Clock::time_point a) {
    return std::chrono::duration<double, std::milli>(Clock::now() - a).count();
}
static id<MTLDevice> dev;
static id<MTLFunction> vertex_fn;
static std::atomic<int> salt{1};

struct Case {
    std::string name, text;
    int lights{}, stages{};
    std::vector<uint32_t> cfg;
};
struct Times {
    double library{}, function{}, pipeline{};
    double Total() const { return library + function + pipeline; }
};

static std::string Read(const std::string& p) {
    std::ifstream f(p, std::ios::binary);
    std::stringstream s;
    s << f.rdbuf();
    return s.str();
}

// Nothing may come out of Metal's cache, so every compile gets a result of its own.
static std::string Salted(std::string t) {
    const size_t s = t.find("struct main0_out"), e = t.find(" [[color(0)]]", s);
    const size_t b = t.rfind(' ', e - 1) + 1;
    const std::string member = t.substr(b, e - b);
    char line[128];
    std::snprintf(line, sizeof(line), "out.%s.x += %.9g;\n    ", member.c_str(), 1e-3 + salt++ * 1e-6);
    t.insert(t.rfind("return out;"), line);
    return t;
}

enum Mode { Fast, Safe, Small };
static MTLCompileOptions* Options(Mode m) {
    MTLCompileOptions* o = [MTLCompileOptions new];
    o.languageVersion = MTLLanguageVersion3_0;
    o.mathMode = m == Safe ? MTLMathModeSafe : MTLMathModeFast;
    o.mathFloatingPointFunctions =
        m == Safe ? MTLMathFloatingPointFunctionsPrecise : MTLMathFloatingPointFunctionsFast;
    o.optimizationLevel = m == Small ? MTLLibraryOptimizationLevelSize : MTLLibraryOptimizationLevelDefault;
    return o;
}

static id<MTLLibrary> Library(const std::string& text, Mode m) {
    NSError* err = nil;
    id<MTLLibrary> l = [dev newLibraryWithSource:@(text.c_str()) options:Options(m) error:&err];
    if (!l) { std::printf("LIBRARY FAILED %s\n", err.localizedDescription.UTF8String); std::exit(1); }
    return l;
}

static MTLRenderPipelineDescriptor* Descriptor(id<MTLFunction> f, bool blend, MTLPixelFormat fmt) {
    MTLRenderPipelineDescriptor* d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = vertex_fn;
    d.fragmentFunction = f;
    d.colorAttachments[0].pixelFormat = fmt;
    d.colorAttachments[0].blendingEnabled = blend;
    d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
    d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    return d;
}

static double Pipeline(id<MTLFunction> f, bool blend = true, MTLPixelFormat fmt = MTLPixelFormatRGBA8Unorm) {
    NSError* err = nil;
    MTLRenderPipelineDescriptor* d = Descriptor(f, blend, fmt);
    const auto t = Clock::now();
    id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d error:&err];
    const double ms = Ms(t);
    if (!p) { std::printf("PIPELINE FAILED %s\n", err.localizedDescription.UTF8String); std::exit(1); }
    return ms;
}

static Times Compile(const std::string& text, Mode m, __strong id<MTLFunction>* out = nullptr) {
    @autoreleasepool {
        const std::string s = Salted(text);
        Times r;
        auto t = Clock::now();
        id<MTLLibrary> l = Library(s, m);
        r.library = Ms(t);
        t = Clock::now();
        id<MTLFunction> f = [l newFunctionWithName:@"main0"];
        r.function = Ms(t);
        r.pipeline = Pipeline(f);
        if (out) *out = f;
        return r;
    }
}

static double Median(std::vector<double> v) {
    if (v.empty()) return 0;
    std::sort(v.begin(), v.end());
    return v[v.size() / 2];
}
static void Report(const char* name, const std::vector<Times>& v) {
    std::vector<double> l, f, p, t;
    double sum = 0;
    for (const auto& x : v) {
        l.push_back(x.library); f.push_back(x.function); p.push_back(x.pipeline); t.push_back(x.Total());
        sum += x.Total();
    }
    std::printf("%-34s read %7.1f  function %7.1f  gpu code %7.1f  total %7.1f  worst %7.1f  sum %8.0f ms (%zu)\n",
                name, Median(l), Median(f), Median(p), Median(t), *std::max_element(t.begin(), t.end()), sum, v.size());
    std::fflush(stdout);
}

static id<MTLFunction> Specialize(id<MTLLibrary> l, const Case& c, double& ms) {
    MTLFunctionConstantValues* v = [MTLFunctionConstantValues new];
    for (int i = 0; i < 144; i++) {
        const int vec = i / 4;
        const MTLDataType ty = vec < 6 ? MTLDataTypeUInt
                               : vec == 20 || vec == 21 || vec == 34 ? MTLDataTypeFloat : MTLDataTypeInt;
        [v setConstantValue:&c.cfg[i] type:ty atIndex:i];
    }
    NSError* err = nil;
    const auto t = Clock::now();
    id<MTLFunction> f = [l newFunctionWithName:@"main0" constantValues:v error:&err];
    ms = Ms(t);
    if (!f) { std::printf("CONSTANTS FAILED %s\n", err.localizedDescription.UTF8String); std::exit(1); }
    return f;
}

int main(int argc, char** argv) {
    @autoreleasepool {
        const std::string dir = argv[1];
        dev = MTLCreateSystemDefaultDevice();
        if (!dev) { std::printf("no Metal device\n"); return 1; }
        std::printf("device %s, %s, %ld cores, concurrent compiles %lu\n", dev.name.UTF8String,
                    NSProcessInfo.processInfo.operatingSystemVersionString.UTF8String,
                    (long)NSProcessInfo.processInfo.activeProcessorCount,
                    (unsigned long)dev.maximumConcurrentCompilationTaskCount);
        dev.shouldMaximizeConcurrentCompilation = YES;
        std::vector<Case> cases;
        std::ifstream list(dir + "/list.csv");
        for (std::string line; std::getline(list, line);) {
            Case c;
            std::stringstream s(line);
            std::string x;
            std::getline(s, c.name, ','); std::getline(s, x, ','); c.lights = std::stoi(x);
            std::getline(s, x, ','); c.stages = std::stoi(x);
            c.text = Read(dir + "/" + c.name + ".metal");
            const std::string cfg = Read(dir + "/" + c.name + ".cfg");
            c.cfg.resize(144); memcpy(c.cfg.data(), cfg.data(), 576);
            cases.push_back(c);
        }
        // Matches the inputs of every shader.
        vertex_fn = [Library(Read(dir + "/vertex.metal"), Fast) newFunctionWithName:@"vs"];

        const std::string trivial = "#include <metal_stdlib>\nusing namespace metal;\nstruct main0_out\n{\n    float4 c [[color(0)]];\n};\nfragment main0_out main0()\n{\n    main0_out out = {};\n    return out;\n}\n";
        std::vector<Times> r;
        for (int i = 0; i < 12; i++) r.push_back(Compile(trivial, Fast));
        std::printf("first compile ever: %.1f ms\n", r[0].Total());
        Report("empty shader", r);

        for (Mode m : {Fast, Safe, Small}) {
            const char* names[] = {"fast math", "safe math", "optimized for size"};
            r.clear();
            for (const auto& c : cases) r.push_back(Compile(c.text, m));
            Report(names[m], r);
            for (int lo : {0, 1, 3, 5}) {
                const int hi = lo == 0 ? 0 : lo == 1 ? 2 : lo == 3 ? 4 : 6;
                std::vector<Times> part;
                for (size_t i = 0; i < cases.size(); i++)
                    if (cases[i].lights >= lo && cases[i].lights <= hi) part.push_back(r[i]);
                char n[64]; std::snprintf(n, 64, "    %d-%d lights", lo, hi);
                Report(n, part);
            }
        }

        r.clear();
        for (const auto& c : cases) {
            std::string x = c.text;
            const std::string inc = "#include <simd/simd.h>\n";
            if (const size_t p = x.find(inc); p != std::string::npos) x.erase(p, inc.size());
            r.push_back(Compile(x, Fast));
        }
        Report("without simd.h", r);
        r.clear();
        for (const auto& c : cases) r.push_back(Compile(c.text, Fast));
        Report("fast math again", r);

        // The same function again with another blend mode and format.
        std::vector<double> blend, format, same;
        for (int i = 0; i < 12; i++) {
            id<MTLFunction> f;
            Compile(cases[i].text, Fast, &f);
            same.push_back(Pipeline(f));
            blend.push_back(Pipeline(f, false));
            format.push_back(Pipeline(f, true, MTLPixelFormatRGBA16Float));
        }
        std::printf("same function again %.1f ms, other blending %.1f ms, other format %.1f ms\n",
                    Median(same), Median(blend), Median(format));

        for (const char* name : {"uberunlit", "uberlit"}) {
            r = {Compile(Read(dir + "/" + name + ".metal"), Fast)};
            Report(name, r);
            for (Mode m : {Fast, Small}) {
                const std::string text = Salted(Read(dir + "/" + name + "_const.metal"));
                const auto t = Clock::now();
                id<MTLLibrary> l = Library(text, m);
                std::printf("%s with switches%s, read once: %.1f ms\n", name, m == Small ? " (size)" : "", Ms(t));
                r.clear();
                for (const auto& c : cases) {
                    if ((c.lights != 0) != (std::string(name) == "uberlit")) continue;
                    @autoreleasepool {
                        Times x;
                        id<MTLFunction> f = Specialize(l, c, x.function);
                        x.pipeline = Pipeline(f);
                        r.push_back(x);
                    }
                }
                Report("    each shader from it", r);
            }
        }

        for (int n : {1, 2, 3, 4, 6}) {
            std::atomic<size_t> next{0};
            std::vector<std::thread> threads;
            const auto t = Clock::now();
            for (int i = 0; i < n; i++)
                threads.emplace_back([&] {
                    for (size_t k; (k = next++) < cases.size();) Compile(cases[k].text, Fast);
                });
            for (auto& th : threads) th.join();
            const double ms = Ms(t);
            std::printf("%d threads: %.0f ms for %zu shaders, %.1f per second\n", n, ms, cases.size(), cases.size() * 1000.0 / ms);
            std::fflush(stdout);
        }

        // For Apple's offline compiler, which can build for an iPhone's GPU.
        NSError* err = nil;
        id<MTLBinaryArchive> archive = [dev newBinaryArchiveWithDescriptor:[MTLBinaryArchiveDescriptor new] error:&err];
        id<MTLFunction> f;
        Compile(cases[11].text, Fast, &f);
        [archive addRenderPipelineFunctionsWithDescriptor:Descriptor(f, true, MTLPixelFormatRGBA8Unorm) error:&err];
        [archive serializeToURL:[NSURL fileURLWithPath:@"archive.metallib"] error:&err];
        if (err) std::printf("archive: %s\n", err.localizedDescription.UTF8String);
    }
}
