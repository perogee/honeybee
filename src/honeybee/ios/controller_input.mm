// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <string>
#import <CoreMotion/CoreMotion.h>
#import <GameController/GameController.h>
#import "honeybee/ios/controller_input.h"
#include "honeybee/ios/gravity_check.h"
#include "honeybee/session.h"

using Honeybee::Button;

@implementation ControllerInput {
    bool _active;
    GCController* _controller;
    GravityCheck _gravity;
    bool _documented;
    NSTimeInterval _motionTime;

    CMMotionManager* _phone;

    bool _cursorVisible;
    bool _cursorPressed;
    float _cursorX;
    float _cursorY;
}

- (instancetype)init {
    self = [super init];
    _cursorX = _cursorY = 0.5f;
    _phone = [[CMMotionManager alloc] init];
    _phone.deviceMotionUpdateInterval = 1.0 / 100;
    NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[
             GCControllerDidConnectNotification, GCControllerDidDisconnectNotification,
             GCControllerDidBecomeCurrentNotification
         ]) {
        [center addObserver:self selector:@selector(findController) name:name object:nil];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self detach];
    [_phone stopDeviceMotionUpdates];
}

+ (bool)anyConnected {
    for (GCController* controller in GCController.controllers) {
        if (controller.extendedGamepad) {
            return true;
        }
    }
    return false;
}

- (void)setActive:(bool)active {
    if (_active == active) {
        return;
    }
    if (active) {
        _active = true;
        [self findController];
        [self startMotion];
        [self read];
    } else {
        [self stopMotion];
        [self releaseTouchpad];
        _active = false;
    }
}

// ---------------------------------------------------------------------------------------------

- (void)findController {
    // The one that was used last
    GCController* found = GCController.current;
    if (!found.extendedGamepad || ![GCController.controllers containsObject:found]) {
        found = nil;
        for (GCController* controller in GCController.controllers) {
            if (controller.extendedGamepad) {
                found = controller;
            }
        }
    }
    if (found == _controller) {
        return;
    }
    const bool was_connected = _controller != nil;
    [self stopMotion];
    [self releaseTouchpad];
    [self detach];
    if (_active) {
        Honeybee::ReleaseAllButtons();
    }
    if (found) {
        [self attach:found];
    }
    if (was_connected != (found != nil) && self.connectionChanged) {
        self.connectionChanged(found != nil);
    }
    if (_active) {
        [self startMotion];
        [self read];
    }
}

- (void)attach:(GCController*)controller {
    _controller = controller;
    _gravity = {};
    _documented = _gravity.IsDocumented();
    const bool has_touchpad = [self touchpad] != nil;
    const std::string name = controller.vendorName.UTF8String ?: "?";
    Honeybee::Log("Controller: " + name + (has_touchpad ? ", touchpad" : "") +
                  (controller.motion ? ", motion" : ""));

    __weak ControllerInput* weak_self = self;
    controller.extendedGamepad.valueChangedHandler = ^(GCExtendedGamepad*, GCControllerElement*) {
      [weak_self read];
    };
    [self touchpad].valueChangedHandler = ^(GCControllerDirectionPad*, float, float) {
      [weak_self readTouchpad];
    };
    [self touchpadButton].valueChangedHandler = ^(GCControllerButtonInput*, float, BOOL) {
      [weak_self readTouchpad];
    };
    [self useSystemGestures:false];
}

- (void)detach {
    [self useSystemGestures:true];
    _controller.extendedGamepad.valueChangedHandler = nil;
    [self touchpad].valueChangedHandler = nil;
    [self touchpadButton].valueChangedHandler = nil;
    _controller = nil;
}

// iOS takes screenshots and more with the buttons that are Start and Select here.
- (void)useSystemGestures:(bool)use {
    GCExtendedGamepad* pad = _controller.extendedGamepad;
    const auto state = use ? GCSystemGestureStateEnabled : GCSystemGestureStateDisabled;
    pad.buttonMenu.preferredSystemGestureState = state;
    pad.buttonOptions.preferredSystemGestureState = state;
}

// The same names for the DualShock 4 and the DualSense
- (GCControllerDirectionPad*)touchpad {
    return _controller.physicalInputProfile.dpads[GCInputDualShockTouchpadOne];
}

- (GCControllerButtonInput*)touchpadButton {
    return _controller.physicalInputProfile.buttons[GCInputDualShockTouchpadButton];
}

- (void)read {
    GCExtendedGamepad* pad = _controller.extendedGamepad;
    if (!_active || !pad) {
        return;
    }
    // By place, not by name: A is on the right of the 3DS.
    Honeybee::SetButton(Button::A, pad.buttonB.isPressed);
    Honeybee::SetButton(Button::B, pad.buttonA.isPressed);
    Honeybee::SetButton(Button::X, pad.buttonY.isPressed);
    Honeybee::SetButton(Button::Y, pad.buttonX.isPressed);
    Honeybee::SetButton(Button::Up, pad.dpad.up.isPressed);
    Honeybee::SetButton(Button::Down, pad.dpad.down.isPressed);
    Honeybee::SetButton(Button::Left, pad.dpad.left.isPressed);
    Honeybee::SetButton(Button::Right, pad.dpad.right.isPressed);
    Honeybee::SetButton(Button::L, pad.leftShoulder.isPressed);
    Honeybee::SetButton(Button::R, pad.rightShoulder.isPressed);
    Honeybee::SetButton(Button::ZL, pad.leftTrigger.value > 0.3f);
    Honeybee::SetButton(Button::ZR, pad.rightTrigger.value > 0.3f);
    Honeybee::SetButton(Button::Start, pad.buttonMenu.isPressed);
    Honeybee::SetButton(Button::Select, pad.buttonOptions.isPressed);
    Honeybee::SetCirclePad(pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value);
    Honeybee::SetCStick(pad.rightThumbstick.xAxis.value, pad.rightThumbstick.yAxis.value);
    [self readTouchpad];
}

// ---------------------------------------------------------------------------------------------

- (void)readTouchpad {
    GCControllerDirectionPad* pad = [self touchpad];
    if (!_active || !pad) {
        return;
    }
    const float x = pad.xAxis.value;
    const float y = pad.yAxis.value;
    const bool finger = x != 0 || y != 0; // That's all there is to see if there is one.
    if (finger) {
        // A bit more than the touchpad, so that the corners are easy to reach.
        _cursorX = std::clamp(0.5f + x * 0.54f, 0.0f, 1.0f);
        _cursorY = std::clamp(0.5f - y * 0.54f, 0.0f, 1.0f);
    }
    [self moveCursor:[self touchpadButton].isPressed finger:finger];
}

- (void)releaseTouchpad {
    [self moveCursor:false finger:false];
}

- (void)moveCursor:(bool)pressed finger:(bool)finger {
    unsigned x = 0;
    unsigned y = 0;
    if ((pressed || _cursorPressed) && Honeybee::FindOnBottomScreen(_cursorX, _cursorY, x, y)) {
        if (!pressed) {
            Honeybee::TouchUp();
        } else if (_cursorPressed) {
            Honeybee::TouchMove(x, y);
        } else {
            Honeybee::TouchDown(x, y);
        }
    }
    const bool visible = finger || pressed;
    if (self.cursorChanged && (visible || _cursorVisible)) {
        self.cursorChanged(visible, pressed, _cursorX, _cursorY);
    }
    _cursorPressed = pressed;
    _cursorVisible = visible;
}

// ---------------------------------------------------------------------------------------------

// The phone's sensors are only for playing without a controller.
- (void)startMotion {
    __weak ControllerInput* weak_self = self;
    if (!_controller) {
        if (!_phone.deviceMotionAvailable || _phone.deviceMotionActive) {
            return;
        }
        [_phone startDeviceMotionUpdatesToQueue:NSOperationQueue.mainQueue
                                    withHandler:^(CMDeviceMotion* motion, NSError*) {
                                      [weak_self readPhone:motion];
                                    }];
        return;
    }
    GCMotion* motion = _controller.motion;
    if (!motion) {
        return;
    }
    if (motion.sensorsRequireManualActivation) {
        motion.sensorsActive = YES;
    }
    motion.valueChangedHandler = ^(GCMotion*) {
      [weak_self readControllerMotion];
    };
}

- (void)stopMotion {
    [_phone stopDeviceMotionUpdates];
    GCMotion* motion = _controller.motion;
    motion.valueChangedHandler = nil;
    if (motion.sensorsRequireManualActivation) {
        motion.sensorsActive = NO;
    }
    Honeybee::StopMotion();
}

- (void)readPhone:(CMDeviceMotion*)motion {
    if (!_active || _controller || !motion) {
        return; // This was still on its way.
    }
    const CMAcceleration gravity = motion.gravity;
    const CMAcceleration user = motion.userAcceleration;
    const CMRotationRate rotation = motion.rotationRate;
    Honeybee::Motion result{
        .acceleration = {static_cast<float>(gravity.x + user.x),
                         static_cast<float>(gravity.y + user.y),
                         static_cast<float>(gravity.z + user.z)},
        .rotation = {static_cast<float>(rotation.x), static_cast<float>(rotation.y),
                     static_cast<float>(rotation.z)},
    };
    // The sensors don't care how the phone is held, but the 3DS is always upright.
    for (int turns = self.quarterTurns ? self.quarterTurns() : 0; turns > 0; --turns) {
        Honeybee::TurnLeft(result);
    }
    Honeybee::SetMotion(result);
}

- (void)readControllerMotion {
    GCMotion* motion = _controller.motion;
    if (!_active || !motion) {
        return;
    }
    const GCAcceleration raw = motion.acceleration;
    GravityCheck::Vector rotation{};
    if (motion.hasRotationRate) {
        const GCRotationRate rate = motion.rotationRate;
        rotation = {static_cast<float>(rate.x), static_cast<float>(rate.y),
                    static_cast<float>(rate.z)};
    }
    const NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    const auto acceleration = _gravity.Update(
        {static_cast<float>(raw.x), static_cast<float>(raw.y), static_cast<float>(raw.z)}, rotation,
        static_cast<float>(now - _motionTime));
    _motionTime = now;
    if (_documented != _gravity.IsDocumented()) {
        _documented = _gravity.IsDocumented();
        Honeybee::Log(_documented ? "The controller's acceleration has the documented axes"
                                  : "The controller's acceleration has SDL's axes");
    }
    Honeybee::SetMotion({
        .acceleration = {acceleration[0], acceleration[1], acceleration[2]},
        .rotation = {rotation[0], rotation[1], rotation[2]},
    });
}

@end
