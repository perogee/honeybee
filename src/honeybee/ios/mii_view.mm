// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <cmath>
#include <memory>
#include <random>
#include <vector>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <simd/simd.h>
#import "honeybee/ios/look.h"
#import "honeybee/ios/mii_view.h"
#include "honeybee/mii_head.h"

using Honeybee::MiiFace;
using Honeybee::MiiLook;
using Honeybee::MiiMood;
using Honeybee::MiiMotion;
using Honeybee::MiiPoint;

namespace {

constexpr NSUInteger Samples = 4;
constexpr MTLPixelFormat ColorFormat = MTLPixelFormatBGRA8Unorm;
constexpr MTLPixelFormat DepthFormat = MTLPixelFormatDepth32Float_Stencil8;
constexpr float OutlineWidth = 2.4f; ///< In the Mii's units
constexpr float InkWidth = 0.7f;     ///< Between an arm and what's behind it
constexpr float InkShade = 0.72f;
constexpr float DepthRange = 400;
constexpr float Tilt = 0.056f; ///< Seen from slightly above

/// The outline is the figure itself drawn many times, each moved a little in another direction:
/// 24 times at its full width and 12 times at half of it.
constexpr NSUInteger RingCopies = 24;
constexpr NSUInteger OutlineCopies = 36;

NSString* const ShaderSource = @R"(
#include <metal_stdlib>
using namespace metal;

struct Corner {
    packed_float3 at;
    packed_float2 uv;
};
struct Place {
    float4x4 to_screen;
    float4 color;
    float2 spread;
    float back;
};
struct Shown {
    float4 at [[position]];
    float2 uv;
};

vertex Shown Put(uint i [[vertex_id]], uint copy [[instance_id]],
                 const device Corner* points [[buffer(0)]], constant Place& place [[buffer(1)]]) {
    Shown shown;
    shown.at = place.to_screen * float4(float3(points[i].at), 1.0);
    const bool outer = copy < 24;
    const float turn = float(copy) * 2.0 * M_PI_F / (outer ? 24.0 : 12.0);
    shown.at.xy += place.spread * (outer ? 1.0 : 0.5) * float2(cos(turn), sin(turn));
    shown.at.z += place.back;
    shown.uv = float2(points[i].uv);
    return shown;
}

fragment float4 Plain(constant Place& place [[buffer(1)]]) {
    return place.color;
}

fragment float4 Pictured(Shown shown [[stage_in]], texture2d<float> picture [[texture(0)]]) {
    // Pictures are half of something symmetric, mirrored at their right edge.
    constexpr sampler smooth(filter::linear, mip_filter::linear, s_address::mirrored_repeat,
                             t_address::clamp_to_edge);
    return picture.sample(smooth, float2(shown.uv.x, 1.0 - shown.uv.y));
}
)";

struct Corner {
    float at[3];
    float uv[2];
};

struct Place {
    simd_float4x4 to_screen;
    simd_float4 color;
    simd_float2 spread;
    float back;
};

/// What drawing needs that's the same for every Mii
struct Tools {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLRenderPipelineState> plain;
    id<MTLRenderPipelineState> pictured;
    id<MTLRenderPipelineState> over; ///< Pictures that are see-through
    id<MTLDepthStencilState> behind; ///< Goes under everything that follows
    id<MTLDepthStencilState> solid;  ///< Marks its pixels with the stencil's value
    id<MTLDepthStencilState> ink;    ///< Only on pixels with the stencil's value
    id<MTLDepthStencilState> cover;
};

id<MTLDepthStencilState> DepthState(id<MTLDevice> device, MTLCompareFunction compare, bool write,
                                    MTLCompareFunction stencil, MTLStencilOperation pass) {
    MTLDepthStencilDescriptor* const state = [[MTLDepthStencilDescriptor alloc] init];
    state.depthCompareFunction = compare;
    state.depthWriteEnabled = write;
    MTLStencilDescriptor* const side = [[MTLStencilDescriptor alloc] init];
    side.stencilCompareFunction = stencil;
    side.depthStencilPassOperation = pass;
    state.frontFaceStencil = side;
    state.backFaceStencil = side;
    return [device newDepthStencilStateWithDescriptor:state];
}

/// Nil if the device can't
const Tools* GetTools() {
    static const std::unique_ptr<Tools> tools = []() -> std::unique_ptr<Tools> {
        auto made = std::make_unique<Tools>();
        made->device = MTLCreateSystemDefaultDevice();
        made->queue = [made->device newCommandQueue];
        NSError* error = nil;
        id<MTLLibrary> const library = [made->device newLibraryWithSource:ShaderSource
                                                                  options:nil
                                                                    error:&error];
        if (!library) {
            NSLog(@"Mii shaders: %@", error);
            return nullptr;
        }
        const auto pipeline = [&](NSString* fragment, bool blend) {
            MTLRenderPipelineDescriptor* const state = [[MTLRenderPipelineDescriptor alloc] init];
            state.vertexFunction = [library newFunctionWithName:@"Put"];
            state.fragmentFunction = [library newFunctionWithName:fragment];
            state.rasterSampleCount = Samples;
            state.depthAttachmentPixelFormat = DepthFormat;
            state.stencilAttachmentPixelFormat = DepthFormat;
            MTLRenderPipelineColorAttachmentDescriptor* const color = state.colorAttachments[0];
            color.pixelFormat = ColorFormat;
            color.blendingEnabled = blend;
            color.sourceRGBBlendFactor = MTLBlendFactorOne;
            color.sourceAlphaBlendFactor = MTLBlendFactorOne;
            color.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
            color.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
            return [made->device newRenderPipelineStateWithDescriptor:state error:nil];
        };
        made->plain = pipeline(@"Plain", false);
        made->pictured = pipeline(@"Pictured", false);
        made->over = pipeline(@"Pictured", true);
        if (!made->plain || !made->pictured || !made->over) {
            return nullptr;
        }
        made->behind = DepthState(made->device, MTLCompareFunctionAlways, false,
                                  MTLCompareFunctionAlways, MTLStencilOperationKeep);
        made->solid = DepthState(made->device, MTLCompareFunctionLess, true,
                                 MTLCompareFunctionAlways, MTLStencilOperationReplace);
        made->ink = DepthState(made->device, MTLCompareFunctionLess, true,
                               MTLCompareFunctionEqual, MTLStencilOperationKeep);
        made->cover = DepthState(made->device, MTLCompareFunctionLessEqual, false,
                                 MTLCompareFunctionAlways, MTLStencilOperationKeep);
        return made;
    }();
    return tools.get();
}

simd_float4 ColorOf(UIColor* color) {
    CGFloat r = 0, g = 0, b = 0, a = 1;
    [color getRed:&r green:&g blue:&b alpha:&a];
    return simd_make_float4(r * a, g * a, b * a, a);
}

id<MTLTexture> TextureOf(const Tools& tools, const Honeybee::MiiImage& image) {
    if (image.width <= 0 || image.height <= 0) {
        return nil;
    }
    std::vector<std::uint8_t> pixels = image.rgba;
    for (std::size_t i = 0; i + 3 < pixels.size(); i += 4) {
        for (int k = 0; k < 3; ++k) {
            pixels[i + k] = static_cast<std::uint8_t>(pixels[i + k] * pixels[i + 3] / 255);
        }
    }
    MTLTextureDescriptor* const wanted =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                           width:image.width
                                                          height:image.height
                                                       mipmapped:YES];
    wanted.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> const texture = [tools.device newTextureWithDescriptor:wanted];
    [texture replaceRegion:MTLRegionMake2D(0, 0, image.width, image.height)
               mipmapLevel:0
                 withBytes:pixels.data()
               bytesPerRow:image.width * 4];
    if (texture.mipmapLevelCount > 1) {
        id<MTLCommandBuffer> const commands = [tools.queue commandBuffer];
        id<MTLBlitCommandEncoder> const smaller = [commands blitCommandEncoder];
        [smaller generateMipmapsForTexture:texture];
        [smaller endEncoding];
        [commands commit];
    }
    return texture;
}

struct Piece {
    id<MTLBuffer> points;
    id<MTLBuffer> triangles;
    NSUInteger count = 0;
    id<MTLTexture> picture;
    simd_float4 color{};
    bool over = false;
    bool is_face = false;
};

using Faces = std::array<id<MTLTexture>, static_cast<std::size_t>(MiiFace::Count)>;

/// A Mii's head, ready to be drawn
struct Model {
    MiiLook look;
    std::vector<Piece> pieces;
    Faces faces{}; ///< Those that are missing look like the first.
};

id<MTLBuffer> BufferOf(const Tools& tools, const void* data, std::size_t size) {
    return [tools.device newBufferWithBytes:data
                                     length:size
                                    options:MTLResourceStorageModeShared];
}

std::shared_ptr<Model> MakeModel(const MiiLook& look, int face_size) {
    const Tools* const tools = GetTools();
    const auto head = tools ? Honeybee::BuildMiiHead(look, face_size) : std::nullopt;
    if (!head) {
        return nullptr;
    }
    auto model = std::make_shared<Model>();
    model->look = look;
    std::vector<id<MTLTexture>> pictures;
    for (const auto& image : head->images) {
        pictures.push_back(TextureOf(*tools, image));
    }
    model->faces[0] = pictures[head->face];
    for (const auto& mesh : head->meshes) {
        const auto shape = Honeybee::RoundedMiiShape(mesh.shape);
        if (shape.triangles.empty()) {
            continue;
        }
        std::vector<Corner> points;
        for (std::size_t i = 0; i < shape.positions.size(); ++i) {
            const auto& at = shape.positions[i];
            const auto uv = i < shape.uvs.size() ? shape.uvs[i] : Honeybee::MiiParts::Vec2{};
            points.push_back({{at[0], at[1], at[2]}, {uv[0], uv[1]}});
        }
        Piece piece;
        piece.points = BufferOf(*tools, points.data(), points.size() * sizeof(Corner));
        piece.triangles = BufferOf(*tools, shape.triangles.data(),
                                   shape.triangles.size() * sizeof(std::uint16_t));
        piece.count = shape.triangles.size();
        piece.color = simd_make_float4(mesh.color[0], mesh.color[1], mesh.color[2], 1);
        piece.over = mesh.look == Honeybee::MiiMesh::Look::Picture;
        piece.is_face = mesh.image == head->face;
        if (mesh.image >= 0) {
            piece.picture = pictures[mesh.image];
        }
        model->pieces.push_back(piece);
    }
    return model;
}

/// The other faces, which take as long as the rest of the head
Faces MakeFaces(const MiiLook& look, int face_size) {
    Faces faces{};
    if (const Tools* const tools = GetTools()) {
        for (std::size_t i = 1; i < faces.size(); ++i) {
            faces[i] = TextureOf(
                *tools, Honeybee::MakeMiiFace(look, static_cast<MiiFace>(i), face_size));
        }
    }
    return faces;
}

simd_float4x4 Moved(float x, float y, float z) {
    simd_float4x4 result = matrix_identity_float4x4;
    result.columns[3] = simd_make_float4(x, y, z, 1);
    return result;
}

/// Turns the plane of two axes, the first towards the second
simd_float4x4 Turned(int first, int second, float radians) {
    simd_float4x4 result = matrix_identity_float4x4;
    result.columns[first][first] = std::cos(radians);
    result.columns[first][second] = std::sin(radians);
    result.columns[second][first] = -std::sin(radians);
    result.columns[second][second] = std::cos(radians);
    return result;
}

/// How a figure stands in a picture. All but the turn is in points.
struct Stand {
    CGSize size;
    CGPoint chin;
    CGFloat unit;
    float turn = 0;
};

void Draw(id<MTLRenderCommandEncoder> encoder, const Tools& tools, const Model& model,
          const MiiMotion& motion, MiiFace face, const Stand& stand, simd_float4 outline) {
    const float wide = 2 * stand.unit / stand.size.width;
    const float high = 2 * stand.unit / stand.size.height;
    simd_float4x4 to_screen = matrix_identity_float4x4;
    to_screen.columns[0][0] = wide;
    to_screen.columns[1][1] = high;
    to_screen.columns[2][2] = -1 / DepthRange;
    to_screen.columns[3] = simd_make_float4(2 * stand.chin.x / stand.size.width - 1,
                                            1 - 2 * stand.chin.y / stand.size.height, 0.5f, 1);
    const simd_float4x4 body_place =
        simd_mul(simd_mul(to_screen, Turned(1, 2, Tilt)),
                 simd_mul(Turned(2, 0, stand.turn), Moved(0, 0, -Honeybee::MiiBodyDepth)));
    constexpr auto& neck = Honeybee::MiiNeck;
    const simd_float4x4 turns =
        simd_mul(Turned(0, 1, motion.head[2]),
                 simd_mul(Turned(2, 0, motion.head[1]), Turned(1, 2, motion.head[0])));
    const simd_float4x4 head_place = simd_mul(
        simd_mul(body_place, Moved(neck[0], neck[1] + motion.rise + motion.jump, neck[2])),
        simd_mul(turns, Moved(-neck[0], -neck[1], -neck[2])));

    // The body moves, so its points are new each time.
    struct Part {
        Honeybee::MiiBodyPart::Kind kind;
        Piece piece;
    };
    using Kind = Honeybee::MiiBodyPart::Kind;
    const auto favorite = Honeybee::MiiFavoriteColor(model.look.favorite_color);
    const simd_float4 shirt = simd_make_float4(favorite[0] / 255.0f, favorite[1] / 255.0f,
                                               favorite[2] / 255.0f, 1);
    constexpr auto& legs = Honeybee::MiiLegsColor;
    std::vector<Part> body;
    for (const auto& part : Honeybee::BuildMiiBody(model.look, motion)) {
        std::vector<Corner> points;
        points.reserve(part.positions.size());
        for (const MiiPoint& at : part.positions) {
            points.push_back({{at[0], at[1], at[2]}, {0, 0}});
        }
        Piece piece;
        piece.points = BufferOf(tools, points.data(), points.size() * sizeof(Corner));
        piece.triangles = BufferOf(tools, part.triangles.data(),
                                   part.triangles.size() * sizeof(std::uint16_t));
        piece.count = part.triangles.size();
        piece.color =
            part.kind == Kind::Legs ? simd_make_float4(legs[0], legs[1], legs[2], 1) : shirt;
        body.push_back({part.kind, piece});
    }

    const auto draw = [&](const Piece& piece, const simd_float4x4& where, simd_float4 color,
                          float spread = 0, float back = 0, NSUInteger copies = 1) {
        const Place place{where, color, simd_make_float2(spread * wide, spread * high),
                          back / DepthRange};
        [encoder setVertexBuffer:piece.points offset:0 atIndex:0];
        [encoder setVertexBytes:&place length:sizeof(place) atIndex:1];
        [encoder setFragmentBytes:&place length:sizeof(place) atIndex:1];
        [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                            indexCount:piece.count
                             indexType:MTLIndexTypeUInt16
                           indexBuffer:piece.triangles
                     indexBufferOffset:0
                         instanceCount:copies];
    };

    [encoder setRenderPipelineState:tools.plain];
    if (outline.w > 0) {
        [encoder setDepthStencilState:tools.behind];
        for (const Part& part : body) {
            draw(part.piece, body_place, outline, OutlineWidth, 0, OutlineCopies);
        }
        for (const Piece& piece : model.pieces) {
            if (!piece.over) {
                draw(piece, head_place, outline, OutlineWidth, 0, OutlineCopies);
            }
        }
    }

    [encoder setDepthStencilState:tools.solid];
    for (const Part& part : body) {
        [encoder setStencilReferenceValue:part.kind == Kind::Legs ? 0 : 1];
        draw(part.piece, body_place, part.piece.color);
    }
    [encoder setDepthStencilState:tools.ink];
    [encoder setStencilReferenceValue:1];
    const simd_float4 ink =
        simd_make_float4(shirt.x * InkShade, shirt.y * InkShade, shirt.z * InkShade, 1);
    for (const Part& part : body) {
        if (part.kind == Kind::Arm) {
            constexpr float Behind = 3; // So that it isn't seen on the arm itself
            draw(part.piece, body_place, ink, InkWidth, Behind, RingCopies);
        }
    }

    [encoder setDepthStencilState:tools.solid];
    [encoder setStencilReferenceValue:0];
    for (const bool over : {false, true}) {
        if (over) {
            [encoder setDepthStencilState:tools.cover];
        }
        for (const Piece& piece : model.pieces) {
            if (piece.over != over) {
                continue;
            }
            id<MTLTexture> picture = piece.picture;
            if (piece.is_face && model.faces[static_cast<std::size_t>(face)]) {
                picture = model.faces[static_cast<std::size_t>(face)];
            }
            [encoder setRenderPipelineState:over      ? tools.over
                                            : picture ? tools.pictured
                                                      : tools.plain];
            if (over && !picture) {
                continue;
            }
            [encoder setFragmentTexture:picture atIndex:0];
            draw(piece, head_place, piece.color, 0, over ? -0.1f : 0);
        }
    }
}

/// The pictures that are drawn on, which nobody gets to see
struct Canvas {
    id<MTLTexture> color;
    id<MTLTexture> depth;
};

Canvas MakeCanvas(const Tools& tools, NSUInteger width, NSUInteger height) {
    const auto make = [&](MTLPixelFormat format) {
        MTLTextureDescriptor* const wanted =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                                               width:width
                                                              height:height
                                                           mipmapped:NO];
        wanted.textureType = MTLTextureType2DMultisample;
        wanted.sampleCount = Samples;
        wanted.usage = MTLTextureUsageRenderTarget;
        wanted.storageMode = MTLStorageModeMemoryless;
        return [tools.device newTextureWithDescriptor:wanted];
    };
    return {make(ColorFormat), make(DepthFormat)};
}

MTLRenderPassDescriptor* PassOn(const Canvas& canvas, id<MTLTexture> result) {
    MTLRenderPassDescriptor* const pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = canvas.color;
    pass.colorAttachments[0].resolveTexture = result;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    pass.depthAttachment.texture = canvas.depth;
    pass.depthAttachment.loadAction = MTLLoadActionClear;
    pass.depthAttachment.storeAction = MTLStoreActionDontCare;
    pass.depthAttachment.clearDepth = 1;
    pass.stencilAttachment.texture = canvas.depth;
    pass.stencilAttachment.loadAction = MTLLoadActionClear;
    pass.stencilAttachment.storeAction = MTLStoreActionDontCare;
    return pass;
}

dispatch_queue_t BuildQueue() {
    static dispatch_queue_t const queue = dispatch_queue_create(
        "honeybee.mii.figure", dispatch_queue_attr_make_with_qos_class(
                                   DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    return queue;
}

float Eased(float part) {
    return part * part * (3 - 2 * part);
}

} // Anonymous namespace

UIImage* MiiPicture(const MiiLook& look, float middle, float half, int pixels, UIColor* outline) {
    const Tools* const tools = GetTools();
    const auto model = MakeModel(look, 2 * Honeybee::MiiFaceSize);
    if (!tools || !model) {
        return nil;
    }
    MTLTextureDescriptor* const wanted =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:ColorFormat
                                                           width:pixels
                                                          height:pixels
                                                       mipmapped:NO];
    wanted.usage = MTLTextureUsageRenderTarget;
    wanted.storageMode = MTLStorageModeShared;
    id<MTLTexture> const result = [tools->device newTextureWithDescriptor:wanted];
    id<MTLCommandBuffer> const commands = [tools->queue commandBuffer];
    id<MTLRenderCommandEncoder> const encoder = [commands
        renderCommandEncoderWithDescriptor:PassOn(MakeCanvas(*tools, pixels, pixels), result)];
    MiiMotion motion = Honeybee::MotionOf(MiiMood::Calm, 0);
    motion.head = {};
    const CGFloat unit = pixels / (2 * half);
    const Stand stand{CGSizeMake(pixels, pixels),
                      CGPointMake(pixels / 2.0, pixels / 2.0 + middle * unit), unit};
    Draw(encoder, *tools, *model, motion, MiiFace::Own, stand, ColorOf(outline));
    [encoder endEncoding];
    [commands commit];
    [commands waitUntilCompleted];

    NSMutableData* const data = [NSMutableData dataWithLength:pixels * pixels * 4];
    [result getBytes:data.mutableBytes
         bytesPerRow:pixels * 4
          fromRegion:MTLRegionMake2D(0, 0, pixels, pixels)
         mipmapLevel:0];
    CGDataProviderRef const provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGColorSpaceRef const space = CGColorSpaceCreateDeviceRGB();
    const auto order = static_cast<CGBitmapInfo>(kCGBitmapByteOrder32Little) |
                       static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedFirst);
    CGImageRef const picture = CGImageCreate(pixels, pixels, 8, 32, pixels * 4, space, order,
                                             provider, nullptr, false, kCGRenderingIntentDefault);
    UIImage* const image = [UIImage imageWithCGImage:picture];
    CGImageRelease(picture);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    return image;
}

void PrepareMiis() {
    dispatch_async(BuildQueue(), ^{
      GetTools();
    });
}

// ---------------------------------------------------------------------------------------------

@implementation MiiFaceView {
    UIImageView* _picture;
    int _asked; // Only the last one counts.
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = @"Mii";
    _picture = [[UIImageView alloc] initWithFrame:self.bounds];
    _picture.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _picture.contentMode = UIViewContentModeScaleAspectFill;
    [self addSubview:_picture];
    return self;
}

- (void)setLook:(Honeybee::MiiLook)look {
    _look = look;
    const int asked = ++_asked;
    __weak MiiFaceView* const weak_self = self;
    dispatch_async(BuildQueue(), ^{
      constexpr float Middle = 30;
      constexpr float Half = 46;
      constexpr int Pixels = 512;
      UIColor* const outline = [UIColor colorWithRed:0xc3 / 255.0
                                               green:0xb5 / 255.0
                                                blue:0xb1 / 255.0
                                               alpha:1];
      UIImage* const image = MiiPicture(look, Middle, Half, Pixels, outline);
      dispatch_async(dispatch_get_main_queue(), ^{
        MiiFaceView* const face = weak_self;
        if (face && face->_asked == asked) {
            face->_picture.image = image;
        }
      });
    });
}

@end

// ---------------------------------------------------------------------------------------------

@implementation MiiFigureView {
    std::shared_ptr<Model> _model;
    bool _building;
    bool _changed; // Since the one that's being built
    Canvas _canvas;
    CADisplayLink* _clock;
    CFTimeInterval _last;

    MiiMotion _before; // When the mood began
    MiiMotion _now;
    CFTimeInterval _mood_began;
    CFTimeInterval _blink;

    CGPoint _chin;
    CGPoint _chin_goal;
    CGFloat _unit;
    CGFloat _unit_goal;

    float _turn;
    float _turning; // Radians in a second
    bool _held;
    bool _spin_wanted;
    CFTimeInterval _spin_began;
}

+ (Class)layerClass {
    return CAMetalLayer.class;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = @"Mii";
    CAMetalLayer* const layer = (CAMetalLayer*)self.layer;
    layer.device = GetTools() ? GetTools()->device : nil;
    layer.pixelFormat = ColorFormat;
    layer.opaque = NO;
    _mood = MiiMood::Calm;
    _now = Honeybee::MotionOf(_mood, 0);
    _before = _now;
    _mood_began = CACurrentMediaTime();
    _blink = _mood_began + 3;
    [self addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self
                                                                       action:@selector(drag:)]];
    return self;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [_clock invalidate];
    _clock = nil;
    if (self.window) {
        _last = CACurrentMediaTime();
        _clock = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
        _clock.preferredFrameRateRange = CAFrameRateRangeMake(30, 60, 60);
        [_clock addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    const CGFloat scale = self.traitCollection.displayScale;
    const CGSize size = self.bounds.size;
    CAMetalLayer* const layer = (CAMetalLayer*)self.layer;
    const CGSize pixels =
        CGSizeMake(std::round(size.width * scale), std::round(size.height * scale));
    if (GetTools() && pixels.width > 0 && pixels.height > 0 &&
        !CGSizeEqualToSize(pixels, layer.drawableSize)) {
        layer.contentsScale = scale;
        layer.drawableSize = pixels;
        _canvas = MakeCanvas(*GetTools(), pixels.width, pixels.height);
    }
}

- (void)setLook:(MiiLook)look {
    // Its size is only the body's, which is drawn from the look itself. The rest is made anew.
    MiiLook resized = _look;
    resized.height = look.height;
    resized.width = look.width;
    const bool only_size = _model && resized == look;
    _look = look;
    if (only_size) {
        _model->look.height = look.height;
        _model->look.width = look.width;
        return;
    }
    _changed = true;
    [self build];
}

- (void)setMood:(MiiMood)mood {
    if (mood == _mood) {
        return;
    }
    _mood = mood;
    _before = _now;
    _mood_began = CACurrentMediaTime();
}

// Away from the main thread, so sliders stay smooth. Skips to the latest look. The other faces
// come when nothing else is waiting.
- (void)build {
    if (_building || !_changed) {
        return;
    }
    _building = true;
    _changed = false;
    const MiiLook look = _look;
    __weak MiiFigureView* const weak_self = self;
    dispatch_async(BuildQueue(), ^{
      const auto model = MakeModel(look, Honeybee::LargeMiiFaceSize);
      dispatch_async(dispatch_get_main_queue(), ^{
        [weak_self show:model];
      });
    });
}

- (void)show:(std::shared_ptr<Model>)model {
    _building = false;
    _model = model;
    if (_changed) {
        [self build];
        return;
    }
    if (!model) {
        return;
    }
    model->look.height = _look.height;
    model->look.width = _look.width;
    if (_spin_wanted) {
        _spin_wanted = false;
        _spin_began = CACurrentMediaTime();
    }
    _building = true;
    const MiiLook look = model->look;
    __weak MiiFigureView* const weak_self = self;
    dispatch_async(BuildQueue(), ^{
      const Faces faces = MakeFaces(look, Honeybee::LargeMiiFaceSize);
      dispatch_async(dispatch_get_main_queue(), ^{
        for (std::size_t i = 1; i < faces.size(); ++i) {
            model->faces[i] = faces[i];
        }
        MiiFigureView* const view = weak_self;
        if (view) {
            view->_building = false;
            [view build];
        }
      });
    });
}

- (void)placeChin:(CGPoint)chin unit:(CGFloat)unit {
    if (_unit == 0) {
        _chin = chin;
        _unit = unit;
    }
    _chin_goal = chin;
    _unit_goal = unit;
}

- (void)spinIn {
    _spin_wanted = true;
    _spin_began = 0;
}

- (void)turnBy:(float)radians {
    _turning = 0;
    _turn += radians;
}

- (void)drag:(UIPanGestureRecognizer*)drag {
    constexpr CGFloat RadiansPerPoint = 0.012;
    _held = drag.state == UIGestureRecognizerStateBegan ||
            drag.state == UIGestureRecognizerStateChanged;
    _turn += [drag translationInView:self].x * RadiansPerPoint;
    [drag setTranslation:CGPointZero inView:self];
    _turning = _held ? 0 : [drag velocityInView:self].x * RadiansPerPoint;
}

- (void)tick {
    const CFTimeInterval now = CACurrentMediaTime();
    const float passed = std::clamp(static_cast<float>(now - _last), 0.0f, 0.1f);
    _last = now;
    if (!_held) {
        _turn += _turning * passed;
        _turning *= std::exp(-3 * passed);
    }
    const CGFloat nearer = 1 - std::exp(-9 * passed);
    _chin.x += (_chin_goal.x - _chin.x) * nearer;
    _chin.y += (_chin_goal.y - _chin.y) * nearer;
    _unit += (_unit_goal - _unit) * nearer;

    const double in_mood = now - _mood_began;
    constexpr float MoodChange = 0.4f;
    const float part = Eased(std::clamp(static_cast<float>(in_mood) / MoodChange, 0.0f, 1.0f));
    _now = Honeybee::Blend(_before, Honeybee::MotionOf(_mood, in_mood), part);
    if (UIAccessibilityIsReduceMotionEnabled()) {
        _now.jump = 0;
    }

    const Tools* const tools = GetTools();
    if (!tools || !_model || !_canvas.color || _unit <= 0 || _spin_wanted) {
        return;
    }
    Stand stand{self.bounds.size, _chin, _unit, _turn};
    if (_spin_began > 0) {
        constexpr float SpinTime = 1.5f;
        constexpr float Turns = 3;
        const float at = std::min(static_cast<float>(now - _spin_began) / SpinTime, 1.0f);
        const float left = std::pow(1 - at, 3.0f);
        if (!UIAccessibilityIsReduceMotionEnabled()) {
            stand.turn -= left * Turns * 2 * static_cast<float>(M_PI);
            // Goes a little too high before it settles.
            const float past = 1 - at;
            const float below = past * past * (2.2f * past - 1.2f);
            stand.chin.y += below * stand.size.height;
        }
        if (at >= 1) {
            _spin_began = 0;
        }
    }
    id<CAMetalDrawable> const drawable = [(CAMetalLayer*)self.layer nextDrawable];
    if (!drawable) {
        return;
    }
    id<MTLCommandBuffer> const commands = [tools->queue commandBuffer];
    id<MTLRenderCommandEncoder> const encoder =
        [commands renderCommandEncoderWithDescriptor:PassOn(_canvas, drawable.texture)];
    Draw(encoder, *tools, *_model, _now, [self faceAt:now], stand, ColorOf(AmberColor()));
    [encoder endEncoding];
    [commands presentDrawable:drawable];
    [commands commit];
}

- (MiiFace)faceAt:(CFTimeInterval)now {
    switch (_mood) {
    case MiiMood::Thinking:
        return MiiFace::Thinking;
    case MiiMood::Happy:
        return MiiFace::Happy;
    default:
        break;
    }
    constexpr CFTimeInterval Closed = 0.13;
    if (now < _blink) {
        return MiiFace::Own;
    }
    if (now < _blink + Closed) {
        return MiiFace::Blinking;
    }
    static std::minstd_rand random{std::random_device{}()};
    _blink = now + std::uniform_real_distribution<double>{2.0, 5.0}(random);
    return MiiFace::Own;
}

@end
