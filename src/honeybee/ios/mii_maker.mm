// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <cmath>
#include <vector>
#import <Metal/Metal.h>
#import <SceneKit/SceneKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import "honeybee/ios/mii_maker.h"
#include "honeybee/mii_head.h"
#include "honeybee/mii_parts.h"

using Honeybee::MiiLook;
using Honeybee::MiiPart;
using Honeybee::MiiSetting;

namespace {

NSString* const WelcomeKey = @"WelcomeShown";

/// The app's color. Views that aren't on the screen yet don't have it as their tint.
UIColor* Honey() {
    return [UIColor colorWithRed:0.97 green:0.70 blue:0.17 alpha:1];
}

/// How many colors a setting chooses from
int ColorCount(int MiiLook::*value) {
    if (value == &MiiLook::skin_color || value == &MiiLook::eye_color ||
        value == &MiiLook::glasses_color) {
        return 6;
    }
    if (value == &MiiLook::mouth_color) {
        return 5;
    }
    if (value == &MiiLook::favorite_color) {
        return 12;
    }
    return 8;
}

UIColor* ColorOf(int MiiLook::*value, int index) {
    std::array<std::uint8_t, 3> rgb;
    if (value == &MiiLook::favorite_color) {
        rgb = Honeybee::MiiFavoriteColor(index);
    } else if (value == &MiiLook::skin_color) {
        rgb = Honeybee::MiiSkinColor(index);
    } else if (value == &MiiLook::eye_color) {
        rgb = Honeybee::MiiEyeColor(index);
    } else if (value == &MiiLook::mouth_color) {
        rgb = Honeybee::MiiLipColor(index);
    } else if (value == &MiiLook::glasses_color) {
        rgb = Honeybee::MiiGlassesColor(index);
    } else {
        rgb = Honeybee::MiiHairColor(index);
    }
    return [UIColor colorWithRed:rgb[0] / 255.0 green:rgb[1] / 255.0 blue:rgb[2] / 255.0 alpha:1];
}

UIImage* ImageOf(const Honeybee::MiiImage& image) {
    NSData* const data = [NSData dataWithBytes:image.rgba.data() length:image.rgba.size()];
    CGDataProviderRef const provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGColorSpaceRef const space = CGColorSpaceCreateDeviceRGB();
    CGImageRef const picture =
        CGImageCreate(image.width, image.height, 8, 32, image.width * 4, space,
                      kCGBitmapByteOrderDefault | kCGImageAlphaLast, provider, nullptr, false,
                      kCGRenderingIntentDefault);
    UIImage* const result = [UIImage imageWithCGImage:picture];
    CGImageRelease(picture);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    return result;
}

// MiiLight, on the part's own color. The color has its coverage multiplied in already.
NSString* Shading() {
    using Light = Honeybee::MiiLight;
    static NSString* const shading = [NSString
        stringWithFormat:@"float3 n = normalize(_surface.normal);\n"
                          "float3 from = normalize(float3(%f, %f, %f));\n"
                          "float facing = max(dot(n, from), 0.0);\n"
                          "float3 h = normalize(from + float3(0.0, 0.0, 1.0));\n"
                          "float gray = %f + %f * facing + %f * pow(max(dot(n, h), 0.0), %f);\n"
                          "_output.color.rgb = min(_output.color.rgb * (%f + %f * facing) +\n"
                          "    _output.color.a * gray, float3(_output.color.a));\n",
                         Light::from[0], Light::from[1], Light::from[2], Light::glow, Light::soft,
                         Light::shine, Light::shine_power, Light::ambient, Light::diffuse];
    return shading;
}

SCNVector3 Vector(float x, float y, float z) {
    return SCNVector3Make(x, y, z);
}

SCNNode* NodeOf(const Honeybee::MiiMesh& mesh, const std::vector<Honeybee::MiiImage>& images) {
    const auto& shape = mesh.shape;
    std::vector<SCNVector3> positions;
    std::vector<SCNVector3> normals;
    std::vector<CGPoint> uvs;
    for (std::size_t i = 0; i < shape.positions.size(); ++i) {
        const auto& p = shape.positions[i];
        positions.push_back(Vector(p[0], p[1], p[2]));
        const auto n = i < shape.normals.size() ? shape.normals[i]
                                                : Honeybee::MiiParts::Vec3{0, 0, 1};
        normals.push_back(Vector(n[0], n[1], n[2]));
        // Pictures are stored top row first.
        const auto uv = i < shape.uvs.size() ? shape.uvs[i] : Honeybee::MiiParts::Vec2{0, 0};
        uvs.push_back(CGPointMake(uv[0], 1 - uv[1]));
    }
    NSMutableArray<SCNGeometrySource*>* const sources = [NSMutableArray array];
    [sources addObject:[SCNGeometrySource geometrySourceWithVertices:positions.data()
                                                               count:positions.size()]];
    [sources addObject:[SCNGeometrySource geometrySourceWithNormals:normals.data()
                                                              count:normals.size()]];
    [sources addObject:[SCNGeometrySource geometrySourceWithTextureCoordinates:uvs.data()
                                                                         count:uvs.size()]];
    NSData* const indices = [NSData dataWithBytes:shape.triangles.data()
                                           length:shape.triangles.size() * sizeof(std::uint16_t)];
    SCNGeometryElement* const element =
        [SCNGeometryElement geometryElementWithData:indices
                                      primitiveType:SCNGeometryPrimitiveTypeTriangles
                                     primitiveCount:shape.triangles.size() / 3
                                      bytesPerIndex:sizeof(std::uint16_t)];
    SCNGeometry* const geometry = [SCNGeometry geometryWithSources:sources elements:@[ element ]];
    SCNMaterial* const material = [SCNMaterial material];
    material.lightingModelName = SCNLightingModelConstant;
    SCNNode* const node = [SCNNode nodeWithGeometry:geometry];
    if (mesh.look == Honeybee::MiiMesh::Look::Picture && mesh.image >= 0 &&
        mesh.image < static_cast<int>(images.size())) {
        material.diffuse.contents = ImageOf(images[mesh.image]);
        // Glasses are half a picture, mirrored for the other half.
        material.diffuse.wrapS = SCNWrapModeMirror;
        material.diffuse.wrapT = SCNWrapModeClamp;
        material.transparencyMode = SCNTransparencyModeAOne;
        material.blendMode = SCNBlendModeAlpha;
        material.writesToDepthBuffer = NO;
        node.renderingOrder = 10;
    } else {
        if (mesh.image >= 0 && mesh.image < static_cast<int>(images.size())) {
            // The face line's picture is half the face, mirrored for the other half.
            material.diffuse.contents = ImageOf(images[mesh.image]);
            material.diffuse.wrapS = SCNWrapModeMirror;
            material.diffuse.wrapT = SCNWrapModeClamp;
        } else {
            material.diffuse.contents = [UIColor colorWithRed:mesh.color[0]
                                                        green:mesh.color[1]
                                                         blue:mesh.color[2]
                                                        alpha:1];
        }
    }
    material.shaderModifiers = @{SCNShaderModifierEntryPointFragment : Shading()};
    geometry.materials = @[ material ];
    return node;
}

// Like Mii Maker's pictures: from the front, almost level, the head filling the height.
constexpr float FullMiddle = 36.5f;
constexpr float FullScale = 45;

/// The head as a scene, seen from a camera centered on `middle` that shows `scale` above and
/// below it
SCNScene* SceneOf(const Honeybee::MiiHead& head, float middle, float scale, SCNNode** eye_out) {
    SCNScene* const scene = [SCNScene scene];
    scene.background.contents = UIColor.clearColor;
    for (const auto& mesh : head.meshes) {
        [scene.rootNode addChildNode:NodeOf(mesh, head.images)];
    }
    constexpr float Tilt = 0.056f;
    constexpr float Distance = 200;
    SCNCamera* const camera = [SCNCamera camera];
    camera.usesOrthographicProjection = YES;
    camera.orthographicScale = scale;
    camera.zNear = 1;
    camera.zFar = 400;
    SCNNode* const eye = [SCNNode node];
    eye.camera = camera;
    eye.position = Vector(0, middle + Distance * std::sin(Tilt), Distance * std::cos(Tilt));
    eye.eulerAngles = Vector(-Tilt, 0, 0);
    [scene.rootNode addChildNode:eye];
    *eye_out = eye;
    return scene;
}

/// The whole head, or nil without the parts
SCNScene* FaceScene(const MiiLook& look, SCNNode** eye) {
    const auto head = Honeybee::BuildMiiHead(look);
    return head ? SceneOf(*head, FullMiddle, FullScale, eye) : nil;
}

/// The settings chosen from pictures, and the part of the head their pictures show
struct PictureSetting {
    int MiiLook::*value;
    float middle;
    float scale;
};
constexpr PictureSetting PictureSettings[] = {
    {&MiiLook::face_type, FullMiddle, FullScale},
    {&MiiLook::hair_style, FullMiddle, FullScale},
    {&MiiLook::eye_type, 32, 20},
    {&MiiLook::brow_style, 40, 20},
    {&MiiLook::nose_type, 24, 14},
    {&MiiLook::mouth_type, 15, 14},
    {&MiiLook::mustache_type, 14, 18},
    {&MiiLook::beard_type, 16, 32},
    {&MiiLook::glasses_type, 32, 28},
};

const PictureSetting* PictureSettingOf(int MiiLook::*value) {
    for (const PictureSetting& setting : PictureSettings) {
        if (setting.value == value) {
            return &setting;
        }
    }
    return nullptr;
}

/// Draws heads away from the screen, one at a time
SCNRenderer* Painter() {
    static SCNRenderer* painter =
        [SCNRenderer rendererWithDevice:MTLCreateSystemDefaultDevice() options:nil];
    return painter;
}

dispatch_queue_t PainterQueue() {
    static dispatch_queue_t queue =
        dispatch_queue_create("honeybee.mii.pictures", DISPATCH_QUEUE_SERIAL);
    return queue;
}

/// Only on PainterQueue
UIImage* PictureOf(const MiiLook& look, const PictureSetting& setting, CGFloat size) {
    const auto head = Honeybee::BuildMiiHead(look);
    if (!head) {
        return nil;
    }
    SCNNode* eye = nil;
    SCNRenderer* const painter = Painter();
    painter.scene = SceneOf(*head, setting.middle, setting.scale, &eye);
    painter.pointOfView = eye;
    return [painter snapshotAtTime:0
                          withSize:CGSizeMake(size, size)
                  antialiasingMode:SCNAntialiasingModeMultisampling4X];
}

constexpr CGFloat ChoiceSize = 64;

/// A honey ring on the chosen color; a thin one on the others, for colors as dark as the card
void MarkSwatch(UIView* swatch, bool chosen) {
    swatch.layer.borderColor = chosen ? Honey().CGColor : UIColor.systemGray3Color.CGColor;
    swatch.layer.borderWidth = chosen ? 3 : 1;
}

} // namespace

// ---------------------------------------------------------------------------------------------

/// A row of pictures to choose a part from, each the Mii with that part
@interface MiiChoices : UIView <UICollectionViewDataSource, UICollectionViewDelegate>
- (instancetype)initWithLook:(const MiiLook&)look
                     setting:(const MiiSetting*)setting
                      picked:(void (^)(int))picked;
@end

@implementation MiiChoices {
    MiiLook _look;
    const MiiSetting* _setting;
    const PictureSetting* _picture;
    void (^_picked)(int);
    UICollectionView* _list;
    NSMutableDictionary<NSNumber*, UIImage*>* _pictures;
    NSMutableSet<NSNumber*>* _asked;
    int _chosen;
}

- (instancetype)initWithLook:(const MiiLook&)look
                     setting:(const MiiSetting*)setting
                      picked:(void (^)(int))picked {
    self = [super initWithFrame:CGRectZero];
    _look = look;
    _setting = setting;
    _picture = PictureSettingOf(setting->value);
    _picked = [picked copy];
    _pictures = [NSMutableDictionary dictionary];
    _asked = [NSMutableSet set];
    _chosen = look.*(setting->value);

    UICollectionViewFlowLayout* const layout = [[UICollectionViewFlowLayout alloc] init];
    layout.scrollDirection = UICollectionViewScrollDirectionHorizontal;
    layout.itemSize = CGSizeMake(ChoiceSize, ChoiceSize);
    layout.minimumLineSpacing = 8;
    _list = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:layout];
    _list.backgroundColor = UIColor.clearColor;
    _list.showsHorizontalScrollIndicator = NO;
    _list.dataSource = self;
    _list.delegate = self;
    [_list registerClass:UICollectionViewCell.class forCellWithReuseIdentifier:@"choice"];
    _list.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_list];
    [NSLayoutConstraint activateConstraints:@[
        [_list.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_list.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_list.topAnchor constraintEqualToAnchor:self.topAnchor],
        [_list.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [self.heightAnchor constraintEqualToConstant:ChoiceSize],
    ]];
    dispatch_async(dispatch_get_main_queue(), ^{
      [self->_list scrollToItemAtIndexPath:[NSIndexPath indexPathForItem:self->_chosen
                                                               inSection:0]
                          atScrollPosition:UICollectionViewScrollPositionCenteredHorizontally
                                  animated:NO];
    });
    return self;
}

- (NSInteger)collectionView:(UICollectionView*)collectionView
     numberOfItemsInSection:(NSInteger)section {
    return _setting->max + 1;
}

- (UICollectionViewCell*)collectionView:(UICollectionView*)collectionView
                 cellForItemAtIndexPath:(NSIndexPath*)indexPath {
    UICollectionViewCell* const cell =
        [collectionView dequeueReusableCellWithReuseIdentifier:@"choice" forIndexPath:indexPath];
    const int value = static_cast<int>(indexPath.item);
    UIImageView* view = (UIImageView*)[cell.contentView viewWithTag:1];
    if (!view) {
        view = [[UIImageView alloc] initWithFrame:cell.contentView.bounds];
        view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        view.contentMode = UIViewContentModeScaleAspectFit;
        view.tag = 1;
        [cell.contentView addSubview:view];
        cell.contentView.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
        cell.contentView.layer.cornerRadius = 12;
        cell.contentView.clipsToBounds = YES;
        cell.layer.cornerRadius = 12;
        cell.layer.borderColor = Honey().CGColor;
    }
    cell.layer.borderWidth = value == _chosen ? 3 : 0;
    cell.accessibilityLabel = [NSString stringWithFormat:@"%s %d", _setting->name, value + 1];
    cell.isAccessibilityElement = YES;
    NSNumber* const key = @(value);
    view.image = _pictures[key];
    if (!view.image && _picture && ![_asked containsObject:key]) {
        [_asked addObject:key];
        MiiLook look = _look;
        look.*(_setting->value) = value;
        const PictureSetting picture = *_picture;
        const CGFloat size = ChoiceSize * UIScreen.mainScreen.scale;
        __weak MiiChoices* weak_self = self;
        dispatch_async(PainterQueue(), ^{
          UIImage* const image = PictureOf(look, picture, size);
          dispatch_async(dispatch_get_main_queue(), ^{
            [weak_self show:image for:value];
          });
        });
    }
    return cell;
}

- (void)show:(UIImage*)image for:(int)value {
    if (!image) {
        return;
    }
    _pictures[@(value)] = image;
    UICollectionViewCell* const cell =
        [_list cellForItemAtIndexPath:[NSIndexPath indexPathForItem:value inSection:0]];
    ((UIImageView*)[cell.contentView viewWithTag:1]).image = image;
}

- (void)collectionView:(UICollectionView*)collectionView
    didSelectItemAtIndexPath:(NSIndexPath*)indexPath {
    _chosen = static_cast<int>(indexPath.item);
    for (UICollectionViewCell* cell in collectionView.visibleCells) {
        cell.layer.borderWidth = [collectionView indexPathForCell:cell].item == _chosen ? 3 : 0;
    }
    _picked(_chosen);
}

@end

// ---------------------------------------------------------------------------------------------

@implementation MiiFaceView {
    SCNView* _scene_view;
    UIImageView* _placeholder;
    bool _building;
    bool _changed; // Since the one that's being built
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.backgroundColor = UIColor.clearColor;
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = @"Mii";
    _scene_view = [[SCNView alloc] initWithFrame:self.bounds];
    _scene_view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _scene_view.backgroundColor = UIColor.clearColor;
    _scene_view.antialiasingMode = SCNAntialiasingModeMultisampling4X;
    [self addSubview:_scene_view];
    _placeholder = [[UIImageView alloc]
        initWithImage:[UIImage systemImageNamed:@"person.crop.circle.fill"]];
    _placeholder.frame = self.bounds;
    _placeholder.autoresizingMask =
        UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _placeholder.contentMode = UIViewContentModeScaleAspectFit;
    _placeholder.tintColor = UIColor.tertiaryLabelColor;
    [self addSubview:_placeholder];
    return self;
}

- (void)setLook:(Honeybee::MiiLook)look {
    _look = look;
    if (!_scene_view.scene) {
        SCNNode* eye = nil;
        SCNScene* const scene = FaceScene(look, &eye);
        [self show:scene from:eye];
        return;
    }
    _changed = true;
    [self build];
}

// Away from the main thread, so sliders stay smooth. Skips to the latest look.
- (void)build {
    if (_building || !_changed) {
        return;
    }
    _building = true;
    _changed = false;
    const MiiLook look = _look;
    static dispatch_queue_t const queue = dispatch_queue_create(
        "honeybee.mii.face", dispatch_queue_attr_make_with_qos_class(
                                 DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    dispatch_async(queue, ^{
      SCNNode* eye = nil;
      SCNScene* const scene = FaceScene(look, &eye);
      SCNNode* const from = eye;
      dispatch_async(dispatch_get_main_queue(), ^{
        self->_building = false;
        [self show:scene from:from];
        [self build];
      });
    });
}

- (void)show:(SCNScene*)scene from:(SCNNode*)eye {
    _placeholder.hidden = scene != nil;
    _scene_view.hidden = scene == nil;
    _scene_view.scene = scene;
    _scene_view.pointOfView = eye;
}

@end

// ---------------------------------------------------------------------------------------------

/// Only upright, like the main menu
@interface PortraitNavigation : UINavigationController
@end

@implementation PortraitNavigation

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskPortrait;
}

@end

// ---------------------------------------------------------------------------------------------

/// The name and the birthday, which the 3DS gets too
@interface MiiNamePage : UITableViewController <UITextFieldDelegate, UIPickerViewDataSource,
                                                UIPickerViewDelegate>
- (instancetype)initWithMii:(const MiiLook&)mii done:(void (^)(void))done;
@end

@implementation MiiNamePage {
    MiiLook _mii;
    void (^_done)(void);
    UITextField* _name;
    UIPickerView* _birthday;
}

- (instancetype)initWithMii:(const MiiLook&)mii done:(void (^)(void))done {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    _mii = mii;
    _done = [done copy];
    if (_mii.birthday_month == 0) {
        _mii.birthday_month = 1;
        _mii.birthday_day = 1;
    }
    self.title = @"Name & Birthday";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave
                                                      target:self
                                                      action:@selector(save)];

    _name = [[UITextField alloc] init];
    _name.text = @(_mii.name.c_str()) ?: @"";
    _name.placeholder = @"Name";
    _name.clearButtonMode = UITextFieldViewModeWhileEditing;
    _name.returnKeyType = UIReturnKeyDone;
    _name.autocorrectionType = UITextAutocorrectionTypeNo;
    _name.delegate = self;
    _name.translatesAutoresizingMaskIntoConstraints = NO;
    [_name addTarget:self
                  action:@selector(nameChanged)
        forControlEvents:UIControlEventEditingChanged];

    _birthday = [[UIPickerView alloc] init];
    _birthday.dataSource = self;
    _birthday.delegate = self;
    _birthday.translatesAutoresizingMaskIntoConstraints = NO;
    [_birthday selectRow:_mii.birthday_month - 1 inComponent:0 animated:NO];
    [_birthday selectRow:std::max(_mii.birthday_day, 1) - 1 inComponent:1 animated:NO];
    [self nameChanged];
    return self;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskPortrait;
}

- (void)nameChanged {
    self.navigationItem.rightBarButtonItem.enabled =
        [_name.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length >
        0;
}

- (BOOL)textField:(UITextField*)field
    shouldChangeCharactersInRange:(NSRange)range
                replacementString:(NSString*)text {
    // As many as a 3DS keeps, in UTF-16 like NSString counts
    return [field.text stringByReplacingCharactersInRange:range withString:text].length <=
           Honeybee::MaxMiiName;
}

- (BOOL)textFieldShouldReturn:(UITextField*)field {
    [field resignFirstResponder];
    return YES;
}

- (void)save {
    _mii.name = [_name.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]
                    .UTF8String;
    if (_mii.name.empty()) {
        return;
    }
    if (!Honeybee::SaveOwnMii(_mii)) {
        UIAlertController* const alert =
            [UIAlertController alertControllerWithTitle:nil
                                                message:@"The Mii couldn't be saved."
                                         preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                                  style:UIAlertActionStyleCancel
                                                handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    if (_done) {
        _done();
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
    return 1;
}

- (NSString*)tableView:(UITableView*)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? @"Name" : @"Birthday";
}

- (NSString*)tableView:(UITableView*)tableView titleForFooterInSection:(NSInteger)section {
    return section == 1 ? @"Your 3DS uses this name and birthday too." : nil;
}

- (UITableViewCell*)tableView:(UITableView*)tableView
        cellForRowAtIndexPath:(NSIndexPath*)indexPath {
    UITableViewCell* const cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                         reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UIView* const shown = indexPath.section == 0 ? static_cast<UIView*>(_name) : _birthday;
    [shown removeFromSuperview];
    [cell.contentView addSubview:shown];
    UILayoutGuide* const margins = cell.contentView.layoutMarginsGuide;
    NSMutableArray<NSLayoutConstraint*>* constraints = [NSMutableArray arrayWithArray:@[
        [shown.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [shown.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [shown.topAnchor constraintEqualToAnchor:margins.topAnchor],
        [shown.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],
    ]];
    [constraints addObject:indexPath.section == 0
                               ? [shown.heightAnchor constraintGreaterThanOrEqualToConstant:32]
                               : [shown.heightAnchor constraintEqualToConstant:160]];
    [NSLayoutConstraint activateConstraints:constraints];
    return cell;
}

- (NSInteger)numberOfComponentsInPickerView:(UIPickerView*)picker {
    return 2;
}

- (NSInteger)pickerView:(UIPickerView*)picker numberOfRowsInComponent:(NSInteger)component {
    return component == 0 ? 12 : 31;
}

- (NSString*)pickerView:(UIPickerView*)picker
            titleForRow:(NSInteger)row
           forComponent:(NSInteger)component {
    if (component == 1) {
        return [NSString stringWithFormat:@"%ld", static_cast<long>(row + 1)];
    }
    NSDateFormatter* const formatter = [[NSDateFormatter alloc] init];
    return formatter.standaloneMonthSymbols[static_cast<NSUInteger>(row)];
}

- (void)pickerView:(UIPickerView*)picker
      didSelectRow:(NSInteger)row
       inComponent:(NSInteger)component {
    static constexpr int Days[] = {31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    const int month = static_cast<int>([picker selectedRowInComponent:0]) + 1;
    const int day =
        std::min(static_cast<int>([picker selectedRowInComponent:1]) + 1, Days[month - 1]);
    if (day != [picker selectedRowInComponent:1] + 1) {
        [picker selectRow:day - 1 inComponent:1 animated:YES];
    }
    _mii.birthday_month = month;
    _mii.birthday_day = day;
}

@end

// ---------------------------------------------------------------------------------------------

@interface MiiMaker () <UITableViewDataSource, UITableViewDelegate>
- (void)startAt:(MiiPart)part;
- (void)startTour;
@end

@implementation MiiMaker {
    MiiLook _mii;
    void (^_done)(void);
    MiiFaceView* _face;
    UIStackView* _parts;
    UITableView* _table;
    MiiPart _part;
    std::vector<const MiiSetting*> _shown;
    // For the tour
    int _tour_frame;
    CFTimeInterval _tour_last;
    std::vector<double> _tour_gaps;
    double _tour_work;
    NSMutableString* _tour_text;
}

- (instancetype)initWithMii:(const MiiLook&)mii done:(void (^)(void))done {
    self = [super initWithNibName:nil bundle:nil];
    _mii = mii;
    _done = [done copy];
    _part = MiiPart::Face;
    self.title = @"Mii";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"Next"
                                         style:UIBarButtonItemStyleDone
                                        target:self
                                        action:@selector(next)];
    return self;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskPortrait;
}

- (void)startAt:(MiiPart)part {
    _part = part;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;

    _face = [[MiiFaceView alloc] init];
    _face.look = _mii;
    _face.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_face];

    UIScrollView* const strip = [[UIScrollView alloc] init];
    strip.showsHorizontalScrollIndicator = NO;
    strip.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:strip];
    _parts = [[UIStackView alloc] init];
    _parts.spacing = 6;
    _parts.translatesAutoresizingMaskIntoConstraints = NO;
    [strip addSubview:_parts];
    for (int i = 0; i <= static_cast<int>(MiiPart::Mole); ++i) {
        const MiiPart part = static_cast<MiiPart>(i);
        UIButton* const button = [UIButton buttonWithType:UIButtonTypeSystem];
        [button setTitle:@(Honeybee::NameOf(part)) forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        button.contentEdgeInsets = UIEdgeInsetsMake(6, 14, 6, 14);
        button.layer.cornerRadius = 15;
        button.tag = i;
        __weak MiiMaker* weak_self = self;
        [button addAction:[UIAction actionWithHandler:^(UIAction*) {
                  [weak_self show:part];
                }]
            forControlEvents:UIControlEventTouchUpInside];
        [_parts addArrangedSubview:button];
    }

    _table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _table.dataSource = self;
    _table.delegate = self;
    _table.allowsSelection = NO;
    _table.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_table];

    UILayoutGuide* const safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_face.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [_face.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [_face.heightAnchor constraintEqualToAnchor:self.view.heightAnchor multiplier:0.3],
        [_face.widthAnchor constraintEqualToAnchor:_face.heightAnchor],
        [strip.topAnchor constraintEqualToAnchor:_face.bottomAnchor constant:8],
        [strip.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [strip.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [strip.heightAnchor constraintEqualToConstant:44],
        [_parts.leadingAnchor constraintEqualToAnchor:strip.contentLayoutGuide.leadingAnchor
                                             constant:16],
        [_parts.trailingAnchor constraintEqualToAnchor:strip.contentLayoutGuide.trailingAnchor
                                              constant:-16],
        [_parts.topAnchor constraintEqualToAnchor:strip.contentLayoutGuide.topAnchor constant:6],
        [_parts.bottomAnchor constraintEqualToAnchor:strip.contentLayoutGuide.bottomAnchor
                                            constant:-6],
        [_parts.heightAnchor constraintEqualToAnchor:strip.frameLayoutGuide.heightAnchor
                                            constant:-12],
        [_table.topAnchor constraintEqualToAnchor:strip.bottomAnchor],
        [_table.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_table.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_table.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
    [self show:_part];
}

- (void)show:(MiiPart)part {
    _part = part;
    _shown.clear();
    for (const MiiSetting& setting : Honeybee::GetMiiSettings()) {
        if (setting.part == part) {
            _shown.push_back(&setting);
        }
    }
    for (UIButton* button in _parts.arrangedSubviews) {
        const bool chosen = button.tag == static_cast<NSInteger>(part);
        button.backgroundColor = chosen ? Honey() : UIColor.tertiarySystemFillColor;
        [button setTitleColor:chosen ? UIColor.blackColor : UIColor.labelColor
                     forState:UIControlStateNormal];
    }
    [_table reloadData];
    [_table setContentOffset:CGPointZero animated:NO];
}

- (void)set:(const MiiSetting*)setting to:(int)value {
    const int fitting = std::clamp(value, 0, setting->max);
    if (_mii.*(setting->value) == fitting) {
        return;
    }
    _mii.*(setting->value) = fitting;
    _face.look = _mii;
}

// For measuring over the cable (HONEYBEE_OPEN_MII=tour): goes through the parts by itself, and
// writes to mii_tour.txt how even the frames are while a part opens, its pictures are picked and scrolled, and a slider is
// dragged.
- (void)startTour {
    _tour_text = [NSMutableString string];
    CADisplayLink* const link = [CADisplayLink displayLinkWithTarget:self
                                                            selector:@selector(tourFrame:)];
    [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)tourFrame:(CADisplayLink*)link {
    static constexpr int StepFrames = 90;
    static constexpr const char* Steps[] = {"opening", "picking", "scrolling", "dragging"};
    const int frame = _tour_frame++ - 60; // The app settles first
    if (_tour_last != 0) {
        _tour_gaps.push_back((link.timestamp - _tour_last) * 1000);
    }
    _tour_last = link.timestamp;
    if (frame < 0) {
        _tour_gaps.clear();
        return;
    }
    const int step = frame / StepFrames;
    const int at = frame % StepFrames;
    if (at == 0 && step > 0) {
        const int last = step - 1;
        const double worst = *std::max_element(_tour_gaps.begin(), _tour_gaps.end());
        const double usual = link.duration * 1000;
        const auto late = std::count_if(_tour_gaps.begin(), _tour_gaps.end(),
                                        [usual](double gap) { return gap > usual * 1.5; });
        [_tour_text appendFormat:@"%s %s: worst %.1f ms, %d late of %d, "
                                  "longest work %.1f ms\n",
                                 Honeybee::NameOf(static_cast<MiiPart>(last / 4)), Steps[last % 4],
                                 worst, static_cast<int>(late),
                                 static_cast<int>(_tour_gaps.size()), _tour_work];
        _tour_gaps.clear();
        _tour_work = 0;
    }
    const int part = step / 4;
    if (part > static_cast<int>(MiiPart::Mole)) {
        NSString* const documents = NSSearchPathForDirectoriesInDomains(
            NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        [_tour_text writeToFile:[documents stringByAppendingPathComponent:@"Honeybee/mii_tour.txt"]
                     atomically:YES
                       encoding:NSUTF8StringEncoding
                          error:nil];
        [link invalidate];
        return;
    }
    const auto find = [self](bool pictures) -> const MiiSetting* {
        for (const MiiSetting* setting : _shown) {
            if (!setting->color && setting->max > 1 &&
                pictures == (PictureSettingOf(setting->value) != nullptr)) {
                return setting;
            }
        }
        return nullptr;
    };
    const CFTimeInterval start = CACurrentMediaTime();
    if (step % 4 == 0 && at == 0) {
        [self show:static_cast<MiiPart>(part)];
    } else if (step % 4 == 1 && at % 10 == 0) {
        if (const MiiSetting* const setting = find(true)) {
            [self set:setting to:(_mii.*(setting->value) + 1) % (setting->max + 1)];
        }
    } else if (step % 4 == 2) {
        NSMutableArray<UIView*>* const views = [NSMutableArray arrayWithObject:_table];
        while (views.count) {
            UIView* const view = views.lastObject;
            [views removeLastObject];
            if ([view isKindOfClass:UICollectionView.class]) {
                UICollectionView* const list = static_cast<UICollectionView*>(view);
                const CGFloat end = list.contentSize.width - list.bounds.size.width;
                list.contentOffset = CGPointMake(std::clamp<CGFloat>(at * 15, 0, std::max<CGFloat>(end, 0)),
                                                 0);
                break;
            }
            [views addObjectsFromArray:view.subviews];
        }
    } else if (step % 4 == 3) {
        if (const MiiSetting* const setting = find(false)) {
            [self set:setting to:at * (setting->max + 1) / StepFrames];
        }
    }
    _tour_work = std::max(_tour_work, (CACurrentMediaTime() - start) * 1000);
}

- (void)next {
    [self.navigationController pushViewController:[[MiiNamePage alloc] initWithMii:_mii
                                                                              done:_done]
                                         animated:YES];
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
    return static_cast<NSInteger>(_shown.size());
}

- (UITableViewCell*)tableView:(UITableView*)tableView
        cellForRowAtIndexPath:(NSIndexPath*)indexPath {
    const MiiSetting* const setting = _shown[static_cast<std::size_t>(indexPath.row)];
    UITableViewCell* const cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                                         reuseIdentifier:nil];
    UILabel* const title = [[UILabel alloc] init];
    title.text = @(setting->name);
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    title.textColor = UIColor.secondaryLabelColor;

    UIView* control;
    const int value = _mii.*(setting->value);
    __weak MiiMaker* weak_self = self;
    if (setting->color) {
        control = [self swatchesFor:setting];
    } else if (PictureSettingOf(setting->value) && Honeybee::MiiParts::IsLoaded()) {
        control = [[MiiChoices alloc] initWithLook:_mii
                                           setting:setting
                                            picked:^(int picked) {
                                              [weak_self set:setting to:picked];
                                            }];
    } else if (setting->max == 1) {
        NSArray<NSString*>* choices = @[ @"Off", @"On" ];
        if (setting->value == &MiiLook::gender) {
            choices = @[ @"Male", @"Female" ];
        } else if (setting->value == &MiiLook::hair_flip) {
            choices = @[ @"Left", @"Right" ];
        }
        UISegmentedControl* const choice = [[UISegmentedControl alloc] initWithItems:choices];
        choice.selectedSegmentIndex = value;
        [choice addAction:[UIAction actionWithHandler:^(UIAction* action) {
                    [weak_self set:setting
                                to:static_cast<int>(
                                       static_cast<UISegmentedControl*>(action.sender)
                                           .selectedSegmentIndex)];
                  }]
            forControlEvents:UIControlEventValueChanged];
        control = choice;
    } else {
        control = [self sliderFor:setting];
    }
    UIStackView* const stack = [[UIStackView alloc] initWithArrangedSubviews:@[ title, control ]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 6;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:stack];
    UILayoutGuide* const margins = cell.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:margins.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],
    ]];
    return cell;
}

/// A slider that stops at whole numbers, with a step down and up on its sides
- (UIView*)sliderFor:(const MiiSetting*)setting {
    UISlider* const slider = [[UISlider alloc] init];
    slider.minimumValue = 0;
    slider.maximumValue = setting->max;
    slider.value = _mii.*(setting->value);
    UILabel* const number = [[UILabel alloc] init];
    number.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
    number.textAlignment = NSTextAlignmentRight;
    number.text = [NSString stringWithFormat:@"%d", _mii.*(setting->value)];
    [number.widthAnchor constraintEqualToConstant:34].active = YES;

    __weak MiiMaker* weak_self = self;
    __weak UISlider* weak_slider = slider;
    __weak UILabel* weak_number = number;
    void (^const set)(int) = ^(int value) {
      const int fitting = std::clamp(value, 0, setting->max);
      weak_slider.value = fitting;
      weak_number.text = [NSString stringWithFormat:@"%d", fitting];
      [weak_self set:setting to:fitting];
    };
    [slider addAction:[UIAction actionWithHandler:^(UIAction*) {
              set(static_cast<int>(std::lround(weak_slider.value)));
            }]
        forControlEvents:UIControlEventValueChanged];
    [slider addAction:[UIAction actionWithHandler:^(UIAction*) {
              weak_slider.value = std::lround(weak_slider.value); // Lands on a step.
            }]
        forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];

    const auto step = ^UIButton*(NSString* symbol, NSString* label, int by) {
      UIButton* const button = [UIButton buttonWithType:UIButtonTypeSystem];
      [button setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
      button.accessibilityLabel = label;
      [button.widthAnchor constraintEqualToConstant:32].active = YES;
      [button addAction:[UIAction actionWithHandler:^(UIAction*) {
                set(static_cast<int>(std::lround(weak_slider.value)) + by);
              }]
          forControlEvents:UIControlEventTouchUpInside];
      return button;
    };
    UIStackView* const row = [[UIStackView alloc] initWithArrangedSubviews:@[
        step(@"minus", @"Less", -1), slider, step(@"plus", @"More", 1), number
    ]];
    row.spacing = 6;
    row.alignment = UIStackViewAlignmentCenter;
    return row;
}

/// Colors to choose from, six to a row
- (UIView*)swatchesFor:(const MiiSetting*)setting {
    const int count = ColorCount(setting->value);
    UIStackView* const rows = [[UIStackView alloc] init];
    rows.axis = UILayoutConstraintAxisVertical;
    rows.spacing = 8;
    rows.alignment = UIStackViewAlignmentLeading;
    NSMutableArray<UIButton*>* const all = [NSMutableArray array];
    __weak MiiMaker* weak_self = self;
    UIStackView* row = nil;
    for (int i = 0; i < count; ++i) {
        if (i % 6 == 0) {
            row = [[UIStackView alloc] init];
            row.spacing = 10;
            [rows addArrangedSubview:row];
        }
        UIButton* const swatch = [UIButton buttonWithType:UIButtonTypeCustom];
        swatch.backgroundColor = ColorOf(setting->value, i);
        swatch.layer.cornerRadius = 16;
        MarkSwatch(swatch, i == _mii.*(setting->value));
        swatch.accessibilityLabel = [NSString stringWithFormat:@"Color %d", i + 1];
        [swatch.widthAnchor constraintEqualToConstant:32].active = YES;
        [swatch.heightAnchor constraintEqualToConstant:32].active = YES;
        [swatch addAction:[UIAction actionWithHandler:^(UIAction* action) {
                    for (UIButton* other in all) {
                        MarkSwatch(other, other == action.sender);
                    }
                    [weak_self set:setting to:i];
                  }]
            forControlEvents:UIControlEventTouchUpInside];
        [all addObject:swatch];
        [row addArrangedSubview:swatch];
    }
    return rows;
}

@end

// ---------------------------------------------------------------------------------------------

/// A page with a title, a picture and buttons at the bottom
@interface WelcomePage : UIViewController
- (instancetype)initWithTitle:(NSString*)title
                      picture:(UIView*)picture
                      buttons:(NSArray<UIButton*>*)buttons;
@end

@implementation WelcomePage {
    NSString* _heading;
    UIView* _picture;
    NSArray<UIButton*>* _buttons;
}

- (instancetype)initWithTitle:(NSString*)title
                      picture:(UIView*)picture
                      buttons:(NSArray<UIButton*>*)buttons {
    self = [super initWithNibName:nil bundle:nil];
    _heading = title;
    _picture = picture;
    _buttons = buttons;
    return self;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskPortrait;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    UILabel* const heading = [[UILabel alloc] init];
    heading.text = _heading;
    heading.font = [UIFont systemFontOfSize:32 weight:UIFontWeightBold];
    heading.textAlignment = NSTextAlignmentCenter;
    heading.numberOfLines = 0;
    heading.translatesAutoresizingMaskIntoConstraints = NO;
    _picture.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView* const buttons = [[UIStackView alloc] initWithArrangedSubviews:_buttons];
    buttons.axis = UILayoutConstraintAxisVertical;
    buttons.spacing = 12;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    for (UIView* view in @[ heading, _picture, buttons ]) {
        [self.view addSubview:view];
    }
    UILayoutGuide* const safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [heading.topAnchor constraintEqualToAnchor:safe.topAnchor constant:48],
        [heading.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:24],
        [heading.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-24],
        [_picture.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [_picture.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
        [_picture.widthAnchor constraintEqualToAnchor:safe.widthAnchor multiplier:0.6],
        [_picture.heightAnchor constraintEqualToAnchor:_picture.widthAnchor],
        [buttons.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:24],
        [buttons.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-24],
        [buttons.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-24],
    ]];
}

@end

namespace {

UIButton* MakeWelcomeButton(NSString* title, bool main, void (^tapped)(void)) {
    UIButton* const button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    if (main) {
        button.backgroundColor = Honey();
        [button setTitleColor:UIColor.blackColor forState:UIControlStateNormal];
        button.layer.cornerRadius = 14;
    }
    [button.heightAnchor constraintEqualToConstant:50].active = YES;
    [button addAction:[UIAction actionWithHandler:^(UIAction*) {
              tapped();
            }]
        forControlEvents:UIControlEventTouchUpInside];
    return button;
}

} // namespace

bool WelcomeShown() {
    return [NSUserDefaults.standardUserDefaults boolForKey:WelcomeKey];
}

namespace {

UIViewController* MakeWelcomeAt(bool second, void (^done)(void)) {
    PortraitNavigation* const navigation = [[PortraitNavigation alloc] init];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    __weak PortraitNavigation* weak_navigation = navigation;
    void (^const finish)(void) = ^{
      [NSUserDefaults.standardUserDefaults setBool:YES forKey:WelcomeKey];
      [weak_navigation.presentingViewController dismissViewControllerAnimated:YES
                                                                   completion:done];
    };

    MiiFaceView* const face = [[MiiFaceView alloc] init];
    face.look = Honeybee::GetOwnMii();
    WelcomePage* const mii_page = [[WelcomePage alloc]
        initWithTitle:@"Let's see your Mii!"
              picture:face
              buttons:@[
                  MakeWelcomeButton(
                      @"Choose Mii Data", true,
                      ^{
                        ChooseMiiData(weak_navigation, ^(bool imported) {
                          if (!imported) {
                              return;
                          }
                          MiiMaker* const maker =
                              [[MiiMaker alloc] initWithMii:Honeybee::GetOwnMii() done:finish];
                          [weak_navigation pushViewController:maker animated:YES];
                        });
                      }),
                  MakeWelcomeButton(@"Skip", false,
                                    ^{
                                      [weak_navigation pushViewController:MakeMiiNamePage(finish)
                                                                 animated:YES];
                                    }),
              ]];

    UIImageView* const hexagon =
        [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"hexagon.fill"]];
    hexagon.contentMode = UIViewContentModeScaleAspectFit;
    hexagon.tintColor = UIColor.systemYellowColor;
    WelcomePage* const first = [[WelcomePage alloc]
        initWithTitle:@"Welcome to Honeybee!"
              picture:hexagon
              buttons:@[ MakeWelcomeButton(@"Continue", true, ^{
                [weak_navigation pushViewController:mii_page animated:YES];
              }) ]];
    navigation.viewControllers = second ? @[ first, mii_page ] : @[ first ];
    return navigation;
}

} // namespace

UIViewController* MakeWelcome(void (^done)(void)) {
    return MakeWelcomeAt(false, done);
}

UIViewController* MakeMiiNamePage(void (^done)(void)) {
    return [[MiiNamePage alloc] initWithMii:Honeybee::GetOwnMii() done:done];
}

/// Answers the file picker. It's kept alive by the picker it answers.
@interface MiiDataPicker : NSObject <UIDocumentPickerDelegate>
@property(nonatomic, weak) UIViewController* from;
@property(nonatomic, copy) void (^done)(bool imported);
@end

@implementation MiiDataPicker

- (void)documentPicker:(UIDocumentPickerViewController*)controller
    didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
    NSURL* const url = urls.firstObject;
    const BOOL scoped = [url startAccessingSecurityScopedResource];
    const std::string error =
        url ? Honeybee::ImportMiiData(url.fileSystemRepresentation) : std::string{};
    if (scoped) {
        [url stopAccessingSecurityScopedResource];
    }
    if (error.empty()) {
        self.done(true);
        return;
    }
    UIAlertController* const alert =
        [UIAlertController alertControllerWithTitle:nil
                                            message:@(error.c_str())
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [self.from presentViewController:alert animated:YES completion:nil];
    self.done(false);
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)controller {
    self.done(false);
}

@end

void ChooseMiiData(UIViewController* from, void (^done)(bool imported)) {
    UIDocumentPickerViewController* const picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeData ]
                                                                    asCopy:YES];
    MiiDataPicker* const answer = [[MiiDataPicker alloc] init];
    answer.from = from;
    answer.done = done;
    picker.delegate = answer;
    static char key;
    objc_setAssociatedObject(picker, &key, answer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [from presentViewController:picker animated:YES completion:nil];
}

UIViewController* MakeMiiTestPage(NSString* page) {
    if ([page hasPrefix:@"welcome"]) {
        return MakeWelcomeAt([page isEqualToString:@"welcome2"], nil);
    }
    MiiMaker* const maker = [[MiiMaker alloc] initWithMii:Honeybee::GetOwnMii() done:nil];
    for (int i = 0; i <= static_cast<int>(MiiPart::Mole); ++i) {
        if ([page caseInsensitiveCompare:@(Honeybee::NameOf(static_cast<MiiPart>(i)))] ==
            NSOrderedSame) {
            [maker startAt:static_cast<MiiPart>(i)];
        }
    }
    PortraitNavigation* const navigation =
        [[PortraitNavigation alloc] initWithRootViewController:maker];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    if ([page isEqualToString:@"tour"]) {
        [maker startTour];
    }
    if ([page isEqualToString:@"name"]) {
        [navigation pushViewController:[[MiiNamePage alloc] initWithMii:Honeybee::GetOwnMii()
                                                                   done:nil]
                              animated:NO];
    }
    return navigation;
}
