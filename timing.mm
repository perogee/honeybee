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

        // What makes a small shader slow to read?
        struct Part { const char* name; const char* decl; const char* args; const char* body; };
        const Part parts[] = {
            {"nothing", "", "", ""},
            {"math", "", "float4 p [[position]]", "o.c = fast::clamp(round(p * 255.0) * 0.0039, 0.0, 1.0); o.c.x = fma(o.c.y, o.c.z, p.x);"},
            {"constant buffer", "struct B { float4 a[8]; int i; };\n", "constant B& b [[buffer(0)]]", "o.c = b.a[b.i];"},
            {"argument buffer", "struct B { float4 a[8]; int i; };\nstruct S { constant B* b [[id(0)]]; };\n", "constant S& s [[buffer(0)]]", "o.c = (*s.b).a[(*s.b).i];"},
            {"stage input", "struct I { float4 a [[user(locn1)]]; float2 b [[user(locn2)]]; };\n", "I i [[stage_in]]", "o.c = i.a + i.b.xyxy;"},
            {"texture sample", "", "texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], float4 p [[position]]", "o.c = t.sample(s, p.xy);"},
            {"texture sample, level", "", "texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], float4 p [[position]]", "o.c = t.sample(s, p.xy, level(p.z));"},
            {"texture sample, bias", "", "texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], float4 p [[position]]", "o.c = t.sample(s, p.xy, bias(p.z));"},
            {"texture size", "", "texture2d<float> t [[texture(0)]]", "o.c = float4(t.get_width(), t.get_height(), 0, 1);"},
            {"texture read", "", "texture2d<float> t [[texture(0)]], float4 p [[position]]", "o.c = t.read(uint2(p.xy));"},
            {"texture buffer read", "", "texture_buffer<float> t [[texture(0)]], float4 p [[position]]", "o.c = t.read(uint(p.x));"},
            {"derivatives", "", "float4 p [[position]]", "o.c = dfdx(p) + dfdy(p.yxzw);"},
            {"discard", "", "float4 p [[position]]", "o.c = p; if (p.x > 5.0) discard_fragment();"},
        };
        auto small = [&](const std::string& inc, const Part& p) {
            return inc + "using namespace metal;\nstruct main0_out\n{\n    float4 c [[color(0)]];\n};\n" + p.decl + "fragment main0_out main0(" + p.args +
                   ")\n{\n    main0_out out = {};\n    main0_out o = {};\n    " + p.body + "\n    out.c = o.c;\n    return out;\n}\n";
        };
        auto measure = [&](const std::string& name, const std::string& text) {
            r.clear();
            for (int i = 0; i < 15; i++) r.push_back(Compile(text, Fast));
            Report(name.c_str(), r);
        };
        auto measure_if = [&](const std::string& name, const std::string& text) {
            NSError* err = nil;
            if (![dev newLibraryWithSource:@(text.c_str()) options:Options(Fast) error:&err]) { std::printf("%s: doesn't compile: %.160s\n", name.c_str(), err.localizedDescription.UTF8String); return; }
            measure(name, text);
        };
        for (int warm = 0; warm < 2; warm++) measure("(warming up)", cases[11].text);
        const std::string all = "#include <metal_stdlib>\n";
        for (const auto& p : parts) measure_if(p.name, small(all, p));
        const std::string few = "#include <metal_types>\n#include <metal_math>\n#include <metal_common>\n#include <metal_geometric>\n#include <metal_graphics>\n#include <metal_texture>\n#include <metal_matrix>\n#include <metal_relational>\n#include <metal_integer>\n";
        measure_if("few headers, texture sample", small(few, parts[5]));
        for (int i : {0, 4, 11}) {
            std::string x = cases[i].text;
            measure(cases[i].name, x);
            for (const char* h : {"#include <metal_stdlib>\n", "#include <simd/simd.h>\n"})
                if (const size_t p = x.find(h); p != std::string::npos) x.replace(p, strlen(h), h[10] == 'm' ? few : "");
            measure_if(cases[i].name + " with few headers", x);
        }
        // Several shaders in one text: is it the text or starting on it that takes the time?
        {
            std::vector<double> v;
            for (int k = 0; k < 8; k++) {
                @autoreleasepool {
                    std::string x;
                    for (int i = 0; i < 8; i++) x += "namespace n" + std::to_string(i) + " {\n" + Salted(cases[i + 3].text) + "\n}\n";
                    // Headers can't be inside a namespace.
                    for (const char* h : {"#include <metal_stdlib>\n", "#include <simd/simd.h>\n"})
                        for (size_t p; (p = x.find(h)) != std::string::npos;) x.erase(p, strlen(h));
                    x = "#include <metal_stdlib>\n#include <simd/simd.h>\n" + x;
                    NSError* err = nil;
                    const auto t = Clock::now();
                    id<MTLLibrary> l = [dev newLibraryWithSource:@(x.c_str()) options:Options(Fast) error:&err];
                    v.push_back(Ms(t));
                    if (!l) { std::printf("8 in one: %.300s\n", err.localizedDescription.UTF8String); break; }
                }
            }
            double sum = 0;
            for (int i = 0; i < 8; i++) sum += Compile(cases[i + 3].text, Fast).library;
            std::printf("8 shaders in one text: %.1f ms, one by one: %.1f ms\n", Median(v), sum);
        }
    }
}
