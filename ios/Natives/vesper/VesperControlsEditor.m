#import "VesperControlsEditor.h"
#import "VesperControlsLayout.h"

// A control within this many points of a middle line snaps to it.
static const CGFloat kSnap = 8;
// Half the side of the resize handle.
static const CGFloat kGrip = 9;

#pragma mark - pixel drawing

// Text in the pixel font, p points a font pixel, with a shadow one pixel down and right.
static void DrawPixelText(NSString *text, CGPoint at, CGFloat p, UIColor *color, BOOL shadow) {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetInterpolationQuality(ctx, kCGInterpolationNone);
    if (shadow) {
        UIImage *dark = VesperPixelText(text, [UIColor colorWithWhite:0.15 alpha:0.9]);
        [dark drawInRect:CGRectMake(at.x + p, at.y + p, dark.size.width * p, dark.size.height * p)];
    }
    UIImage *img = VesperPixelText(text, color);
    [img drawInRect:CGRectMake(at.x, at.y, img.size.width * p, img.size.height * p)];
}

static CGFloat PixelTextWidth(NSString *text, CGFloat p) { return MAX(0, (CGFloat)text.length * 4 - 1) * p; }

// A bevelled box in pixels of p points: an outline with cut corners, a light edge above and left,
// a dark one below and right (the other way round when sunk), the face in between.
static void DrawPixelBox(CGRect r, CGFloat p, UIColor *face, BOOL sunk) {
    CGFloat x = r.origin.x, y = r.origin.y, w = r.size.width, h = r.size.height;
    [[UIColor colorWithWhite:0 alpha:0.85] setFill];
    UIRectFill(CGRectMake(x + p, y, w - 2 * p, h));
    UIRectFill(CGRectMake(x, y + p, w, h - 2 * p));
    [face setFill];
    UIRectFill(CGRectMake(x + p, y + p, w - 2 * p, h - 2 * p));
    UIColor *light = [UIColor colorWithWhite:1 alpha:0.35], *dark = [UIColor colorWithWhite:0 alpha:0.35];
    [(sunk ? dark : light) setFill];
    UIRectFill(CGRectMake(x + p, y + p, w - 2 * p, p));
    UIRectFill(CGRectMake(x + p, y + 2 * p, p, h - 3 * p));
    [(sunk ? light : dark) setFill];
    UIRectFill(CGRectMake(x + p, y + h - 2 * p, w - 2 * p, p));
    UIRectFill(CGRectMake(x + w - 2 * p, y + p, p, h - 3 * p));
}

#pragma mark - widgets

typedef NS_ENUM(NSInteger, VCEStyle) { VCEStylePlain, VCEStyleGo, VCEStyleDanger, VCEStyleOn };

// A button in the game's style: grey, bevelled, pixel text.
@interface VCEButton : UIControl
@property(nonatomic, copy) NSString *title;
@property(nonatomic) VCEStyle style;
@property(nonatomic, copy) void (^tap)(void);
@end

@implementation VCEButton

+ (instancetype)title:(NSString *)title style:(VCEStyle)style tap:(void (^)(void))tap {
    VCEButton *b = [[self alloc] initWithFrame:CGRectZero];
    b.title = title;
    b.style = style;
    b.tap = tap;
    b.opaque = NO;
    b.backgroundColor = UIColor.clearColor;
    b.contentMode = UIViewContentModeRedraw;
    b.isAccessibilityElement = YES;
    b.accessibilityTraits = UIAccessibilityTraitButton;
    b.accessibilityLabel = title.capitalizedString;
    [b addTarget:b action:@selector(fire) forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)fire { if (self.tap) self.tap(); }
- (void)setTitle:(NSString *)title { _title = title.copy; self.accessibilityLabel = title.capitalizedString; [self setNeedsDisplay]; }
- (void)setHighlighted:(BOOL)h { [super setHighlighted:h]; [self setNeedsDisplay]; }
- (void)setEnabled:(BOOL)e { [super setEnabled:e]; self.alpha = e ? 1 : 0.4; }
- (CGFloat)widthFor:(CGFloat)p { return PixelTextWidth(_title, p) + 12 * p; }

- (void)drawRect:(CGRect)rect {
    CGFloat p = floor(self.bounds.size.height / 12);
    UIColor *face;
    switch (_style) {
        case VCEStyleGo: face = [UIColor colorWithRed:0.22 green:0.52 blue:0.24 alpha:0.95]; break;
        case VCEStyleDanger: face = [UIColor colorWithRed:0.62 green:0.18 blue:0.16 alpha:0.95]; break;
        case VCEStyleOn: face = [UIColor colorWithRed:0.25 green:0.42 blue:0.70 alpha:0.95]; break;
        default: face = [UIColor colorWithWhite:0.42 alpha:0.95]; break;
    }
    if (self.highlighted) face = [face colorWithAlphaComponent:0.6];
    CGRect box = CGRectMake(0, (self.bounds.size.height - 12 * p) / 2, self.bounds.size.width, 12 * p);
    DrawPixelBox(box, p, face, self.highlighted);
    CGFloat tx = floor((self.bounds.size.width - PixelTextWidth(_title, p)) / 2 / p) * p;
    DrawPixelText(_title, CGPointMake(tx, box.origin.y + 3.5 * p + (self.highlighted ? p : 0) - p / 2), p, UIColor.whiteColor, YES);
}

@end

// Pixel text on its own.
@interface VCELabel : UIView
@property(nonatomic, copy) NSString *text;
@property(nonatomic) CGFloat px;
@property(nonatomic) UIColor *color;
@end

@implementation VCELabel

+ (instancetype)text:(NSString *)text px:(CGFloat)px {
    VCELabel *l = [[self alloc] initWithFrame:CGRectZero];
    l.text = text;
    l.px = px;
    l.color = UIColor.whiteColor;
    l.opaque = NO;
    l.backgroundColor = UIColor.clearColor;
    l.userInteractionEnabled = NO;
    l.isAccessibilityElement = YES;
    return l;
}

- (void)setText:(NSString *)text { _text = text.copy; self.accessibilityLabel = text.capitalizedString; [self setNeedsDisplay]; }
- (CGSize)fit { return CGSizeMake(PixelTextWidth(_text, _px) + _px, 6 * _px); }
- (void)drawRect:(CGRect)rect { DrawPixelText(_text, CGPointZero, _px, _color, YES); }

@end

// A slider in pixels: a sunk track, the part up to the value lit, a raised knob.
@interface VCESlider : UIControl
@property(nonatomic) CGFloat value, minimum, maximum;
@end

@implementation VCESlider

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.opaque = NO;
    self.backgroundColor = UIColor.clearColor;
    self.contentMode = UIViewContentModeRedraw;
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitAdjustable;
    return self;
}

- (CGFloat)p { return 3; }
- (CGFloat)fraction { return _maximum > _minimum ? (_value - _minimum) / (_maximum - _minimum) : 0; }
- (void)setValue:(CGFloat)value { _value = MIN(_maximum, MAX(_minimum, value)); [self setNeedsDisplay]; }

- (void)drawRect:(CGRect)rect {
    CGFloat p = self.p, w = self.bounds.size.width, h = self.bounds.size.height, knob = 4 * p;
    CGRect track = CGRectMake(0, floor((h - 4 * p) / 2), w, 4 * p);
    DrawPixelBox(track, p, [UIColor colorWithWhite:0.1 alpha:0.9], YES);
    CGFloat x = round((w - knob) * self.fraction / p) * p;
    [[UIColor colorWithRed:0.45 green:0.75 blue:0.45 alpha:0.9] setFill];
    UIRectFill(CGRectMake(p * 2, track.origin.y + p * 2 - p / 2, MAX(0, x - p), p));
    DrawPixelBox(CGRectMake(x, floor((h - 10 * p) / 2), knob, 10 * p), p, [UIColor colorWithWhite:0.72 alpha:1], NO);
}

- (void)follow:(UITouch *)touch {
    CGFloat knob = 4 * self.p, x = [touch locationInView:self].x - knob / 2;
    self.value = _minimum + (_maximum - _minimum) * MIN(1, MAX(0, x / MAX(1, self.bounds.size.width - knob)));
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event { [self follow:touch]; return YES; }
- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event { [self follow:touch]; return YES; }

- (void)accessibilityIncrement { self.value += (_maximum - _minimum) / 10; [self sendActionsForControlEvents:UIControlEventValueChanged]; }
- (void)accessibilityDecrement { self.value -= (_maximum - _minimum) / 10; [self sendActionsForControlEvents:UIControlEventValueChanged]; }

@end

// A dark panel with a pixel border.
@interface VCEPanel : UIView
@end

@implementation VCEPanel

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.opaque = NO;
    self.backgroundColor = UIColor.clearColor;
    self.contentMode = UIViewContentModeRedraw;
    return self;
}

- (void)drawRect:(CGRect)rect { DrawPixelBox(self.bounds, 3, [UIColor colorWithWhite:0.1 alpha:0.9], NO); }

// A touch on the panel itself stays here: it doesn't reach the editor and drop the selection.
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {}

@end

// A tile in the Add palette or the key picker: the control's art and its name under it.
@interface VCETile : UIControl
@property(nonatomic) UIView *art;
@property(nonatomic) VCELabel *name;
@property(nonatomic, copy) void (^tap)(void);
@end

@implementation VCETile

- (instancetype)initWithArt:(CGImageRef)art aspect:(CGFloat)aspect name:(NSString *)name tap:(void (^)(void))tap {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _art = [UIView new];
    _art.userInteractionEnabled = NO;
    _art.layer.contents = (__bridge id)art;
    _art.layer.magnificationFilter = kCAFilterNearest;
    _art.bounds = CGRectMake(0, 0, 44 * MIN(2, aspect), 44 * MIN(2, aspect) / aspect);
    [self addSubview:_art];
    if (name) {
        _name = [VCELabel text:name px:2];
        [self addSubview:_name];
    }
    _tap = tap;
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.accessibilityLabel = name.capitalizedString;
    [self addTarget:self action:@selector(fire) forControlEvents:UIControlEventTouchUpInside];
    return self;
}

- (void)fire { if (self.tap) self.tap(); }
- (void)setHighlighted:(BOOL)h { [super setHighlighted:h]; _art.alpha = h ? 0.6 : 1; }

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGSize n = _name ? _name.fit : CGSizeZero;
    CGFloat top = (h - _art.bounds.size.height - (n.height ? n.height + 6 : 0)) / 2;
    _art.center = CGPointMake(w / 2, top + _art.bounds.size.height / 2);
    _name.frame = CGRectMake(round((w - n.width) / 2), CGRectGetMaxY(_art.frame) + 6, n.width, n.height);
}

@end

#pragma mark - the controls as the editor shows them

@interface VCEItem : UIView
@property(nonatomic) VesperControl *control;
@property(nonatomic) UIView *knob;     // the joystick's
@property(nonatomic) VCELabel *note;   // the hotbar's
@property(nonatomic) BOOL selected;
@end

@implementation VCEItem

- (instancetype)initWithControl:(VesperControl *)c {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _control = c;
    self.userInteractionEnabled = NO;
    self.layer.magnificationFilter = kCAFilterNearest;
    self.isAccessibilityElement = YES;
    [self refresh];
    return self;
}

- (void)refresh {
    VesperControl *c = _control;
    self.accessibilityLabel = VesperControlName(c.kind);
    if ([c.kind isEqualToString:@"joystick"]) {
        self.layer.contents = (__bridge id)VesperStickArt(NO);
        if (!_knob) {
            _knob = [UIView new];
            _knob.layer.contents = (__bridge id)VesperStickArt(YES);
            _knob.layer.magnificationFilter = kCAFilterNearest;
            [self addSubview:_knob];
        }
    } else if ([c.kind isEqualToString:@"hotbar"]) {
        // Moved: drawn here, as the game shows it there only once the editor is done.
        self.layer.contents = c.placed ? (__bridge id)VesperHotbarArt() : nil;
        self.backgroundColor = [UIColor colorWithRed:0.4 green:0.8 blue:1 alpha:0.18];
        if (!_note) {
            _note = [VCELabel text:@"tap slots" px:2];
            [self addSubview:_note];
        }
    } else if ([c.kind isEqualToString:@"slot"]) {
        self.layer.contents = (__bridge id)VesperSlotArtShaped(VesperControlText(c), NO, NO, c.w, c.h);
    } else {
        NSString *glyph = VesperControlShowsText(c) ? @"" : VesperControlGlyph(c.kind);
        self.layer.contents = (__bridge id)VesperControlArtShaped(glyph.length ? glyph : nil, VesperControlText(c), NO, c.w, c.h);
    }
    self.alpha = [c.kind isEqualToString:@"hotbar"] ? 1 : MAX(0.25, c.opacity);
    [self setNeedsLayout];
}

- (void)setSelected:(BOOL)selected {
    _selected = selected;
    self.layer.borderColor = [UIColor colorWithRed:1 green:0.9 blue:0.3 alpha:1].CGColor;
    self.layer.borderWidth = selected ? 2 : ([_control.kind isEqualToString:@"hotbar"] ? 1 : 0);
    if (!selected && [_control.kind isEqualToString:@"hotbar"]) self.layer.borderColor = [UIColor colorWithRed:0.4 green:0.8 blue:1 alpha:0.7].CGColor;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    if (_knob) {
        CGFloat k = w * 54 / 124;
        _knob.frame = CGRectMake((w - k) / 2, (h - k) / 2, k, k);
    }
    if (_note) {
        CGSize n = _note.fit;
        // Above it, or under it at the top of the screen.
        BOOL top = self.frame.origin.y < n.height + 8;
        _note.frame = CGRectMake(round((w - n.width) / 2), top ? h + 4 : -n.height - 4, n.width, n.height);
    }
}

@end

#pragma mark - the editor

@interface VesperControlsEditor ()
@property(nonatomic) BOOL overGame;
@property(nonatomic) UIView *canvas;          // landscape, turned if the screen is not
@property(nonatomic) UIImageView *world;      // the drawn game behind (not over the game)
@property(nonatomic) UIView *hotbarArt;       // the game's hotbar, drawn (not over the game)
@property(nonatomic) CAShapeLayer *grid;
@property(nonatomic) UIView *lineX, *lineY;   // the middle lines
@property(nonatomic) NSMutableArray<VesperControl *> *controls;
@property(nonatomic) NSMutableDictionary<NSString *, VCEItem *> *items;
@property(nonatomic) BOOL isDefault;          // the default layout, untouched: Done deletes the file
@property(nonatomic) BOOL gestures;           // tap and hold the screen to use and attack
@property(nonatomic) VCEButton *gestureButton;
@property(nonatomic, copy) NSString *selected;
@property(nonatomic) CGSize laidOut;
// dragging
@property(nonatomic, weak) UITouch *dragTouch;
@property(nonatomic) CGPoint dragOffset, dragStart;
@property(nonatomic) BOOL dragMoved;
@property(nonatomic) BOOL resizing;           // the drag is on the grip
@property(nonatomic) UIView *grip;            // the selected control's resize handle, at its inner corner
@property(nonatomic) VCEButton *trash;
// panels
@property(nonatomic) UIView *toolbar;
@property(nonatomic) VCEPanel *inspector, *sheet;
@property(nonatomic) UIScrollView *sheetScroll;
@end

@implementation VesperControlsEditor

- (instancetype)initWithFrame:(CGRect)frame overGame:(BOOL)overGame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _overGame = overGame;
    _items = [NSMutableDictionary dictionary];
    self.multipleTouchEnabled = NO;
    self.backgroundColor = overGame ? [UIColor colorWithWhite:0 alpha:0.45] : UIColor.blackColor;

    _canvas = [[UIView alloc] initWithFrame:self.bounds];
    [self addSubview:_canvas];
    if (!overGame) {
        _world = [UIImageView new];
        _world.layer.magnificationFilter = kCAFilterNearest;
        [_canvas addSubview:_world];
        UIView *dim = [UIView new];
        dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.32];
        dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        dim.tag = 7;
        [_canvas addSubview:dim];
        _hotbarArt = [UIView new];
        _hotbarArt.layer.contents = (__bridge id)VesperHotbarArt();
        _hotbarArt.layer.magnificationFilter = kCAFilterNearest;
        [_canvas addSubview:_hotbarArt];
    }
    _grid = [CAShapeLayer layer];
    _grid.strokeColor = [UIColor colorWithWhite:1 alpha:0.07].CGColor;
    _grid.lineWidth = 1;
    _grid.fillColor = nil;
    [_canvas.layer addSublayer:_grid];
    _lineX = [UIView new];
    _lineY = [UIView new];
    for (UIView *line in @[_lineX, _lineY]) {
        line.userInteractionEnabled = NO;
        [_canvas addSubview:line];
    }
    [self lightLines:NO y:NO];

    __weak typeof(self) weak = self;
    _trash = [VCEButton title:@"bin" style:VCEStyleDanger tap:nil];
    _trash.userInteractionEnabled = NO;
    _trash.hidden = YES;

    _grip = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 2 * kGrip, 2 * kGrip)];
    _grip.userInteractionEnabled = NO;
    _grip.backgroundColor = UIColor.whiteColor;
    _grip.layer.borderColor = [UIColor colorWithRed:1 green:0.75 blue:0.1 alpha:1].CGColor;
    _grip.layer.borderWidth = 4;
    _grip.hidden = YES;

    _toolbar = [UIView new];
    NSArray *tools = @[
        [VCEButton title:@"cancel" style:VCEStylePlain tap:^{ [weak close:NO]; }],
        [VCEButton title:@"reset" style:VCEStylePlain tap:^{ [weak reset]; }],
        [VCEButton title:@"+ add" style:VCEStylePlain tap:^{ [weak showPalette]; }],
        [VCEButton title:@"share" style:VCEStylePlain tap:^{ [weak showShare]; }],
        [VCEButton title:@"done" style:VCEStyleGo tap:^{ [weak close:YES]; }],
    ];
    for (VCEButton *b in tools) [_toolbar addSubview:b];
    // Under the toolbar: tap and hold the screen to use and attack, or leave that to the buttons.
    _gestures = VesperControlsScreenGestures();
    _gestureButton = [VCEButton title:@"" style:VCEStyleOn tap:^{ [weak toggleGestures]; }];
    [_toolbar addSubview:_gestureButton];
    [self paintGestures];
    [_canvas addSubview:_toolbar];
    [_canvas addSubview:_grip];
    [_canvas addSubview:_trash];

    NSArray<VesperControl *> *saved = VesperControlsLoad();
    _controls = [NSMutableArray array];
    for (VesperControl *c in saved) [_controls addObject:[c copy]];
    _isDefault = saved == nil; // filled in at the first layout pass, when the screen's size is known
    return self;
}

#pragma mark layout

- (CGSize)screen { return _canvas.bounds.size; }
- (CGFloat)pixelScale { return self.window.screen.scale ?: UIScreen.mainScreen.scale; }

- (void)layoutSubviews {
    [super layoutSubviews];
    // Always landscape: a portrait screen (an iPhone that didn't turn) gets the canvas turned.
    CGSize s = self.bounds.size;
    BOOL turn = s.height > s.width;
    _canvas.transform = CGAffineTransformIdentity;
    _canvas.bounds = CGRectMake(0, 0, turn ? s.height : s.width, turn ? s.width : s.height);
    _canvas.center = CGPointMake(s.width / 2, s.height / 2);
    if (turn) _canvas.transform = CGAffineTransformMakeRotation(M_PI_2);
    if (!CGSizeEqualToSize(_laidOut, _canvas.bounds.size)) {
        _laidOut = _canvas.bounds.size;
        if (_isDefault) [self loadDefault];
        [self drawBackground];
        [self rebuild];
    }
}

- (UIEdgeInsets)safe {
    UIEdgeInsets i = self.safeAreaInsets;
    // Turned a quarter clockwise: the canvas's top is the screen's right, its left the screen's top.
    if (self.bounds.size.height > self.bounds.size.width) return UIEdgeInsetsMake(i.right, i.top, i.left, i.bottom);
    return i;
}

- (void)loadDefault {
    _controls = [NSMutableArray array];
    for (VesperControl *c in VesperControlsDefault(self.screen, self.safe, self.pixelScale)) [_controls addObject:c];
    _isDefault = YES;
}

- (void)drawBackground {
    CGSize s = self.screen;
    CGFloat cell = s.width / 24;
    UIBezierPath *path = [UIBezierPath bezierPath];
    for (CGFloat x = fmod(s.width / 2, cell); x < s.width; x += cell) { [path moveToPoint:CGPointMake(x, 0)]; [path addLineToPoint:CGPointMake(x, s.height)]; }
    for (CGFloat y = fmod(s.height / 2, cell); y < s.height; y += cell) { [path moveToPoint:CGPointMake(0, y)]; [path addLineToPoint:CGPointMake(s.width, y)]; }
    _grid.frame = CGRectMake(0, 0, s.width, s.height);
    _grid.path = path.CGPath;
    _lineX.frame = CGRectMake(floor(s.width / 2), 0, 1, s.height);
    _lineY.frame = CGRectMake(0, floor(s.height / 2), s.width, 1);
    if (_world) {
        _world.frame = CGRectMake(0, 0, s.width, s.height);
        _world.image = [self worldFor:s];
        [_canvas viewWithTag:7].frame = _world.frame;
        _hotbarArt.frame = VesperControlsHotbarRect(s, self.pixelScale);
    }
}

// A little landscape in pixels, the same each time: sky, a cloud or two, grassy hills, dirt.
- (UIImage *)worldFor:(CGSize)s {
    int w = 120, h = MAX(40, (int)round(120 * s.height / MAX(1, s.width)));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = YES;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(w, h) format:format] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        __block uint32_t seed = 7;
        float (^rnd)(void) = ^float { seed = seed * 1664525u + 1013904223u; return (seed >> 8) / 16777216.0f; };
        for (int y = 0; y < h; y++) {
            CGFloat t = (CGFloat)y / h;
            [[UIColor colorWithRed:0.42 + 0.3 * t green:0.62 + 0.22 * t blue:0.98 alpha:1] setFill];
            UIRectFill(CGRectMake(0, y, w, 1));
        }
        [[UIColor colorWithWhite:1 alpha:0.9] setFill];
        UIRectFill(CGRectMake(14, 8, 16, 3)); UIRectFill(CGRectMake(18, 6, 8, 2));
        UIRectFill(CGRectMake(70, 12, 20, 3)); UIRectFill(CGRectMake(76, 10, 9, 2));
        for (int x = 0; x < w; x++) {
            int top = (int)(h * 0.62 + 3 * sin(x / 9.0) + 2 * sin(x / 4.3 + 1));
            for (int y = top; y < h; y++) {
                float n = rnd();
                UIColor *c;
                if (y - top < 2) c = n < 0.2 ? [UIColor colorWithRed:0.30 green:0.52 blue:0.18 alpha:1] : [UIColor colorWithRed:0.38 green:0.64 blue:0.24 alpha:1];
                else if (y - top > 12 && n < 0.05) c = [UIColor colorWithWhite:0.5 alpha:1];
                else c = n < 0.25 ? [UIColor colorWithRed:0.40 green:0.27 blue:0.16 alpha:1] : [UIColor colorWithRed:0.47 green:0.33 blue:0.20 alpha:1];
                [c setFill];
                UIRectFill(CGRectMake(x, y, 1, 1));
            }
        }
    }];
}

- (CGFloat)unit { return VesperControlsUnit(); }

- (CGRect)frameOf:(VesperControl *)c { return VesperControlFrame(c, self.screen, self.pixelScale); }

// A control after its place, size, shape or key changed.
- (void)show:(VesperControl *)c {
    VCEItem *item = _items[c.ident];
    [item refresh];
    item.frame = [self frameOf:c];
    [item setNeedsLayout];
    [self showGrip];
}

// The hotbar is the player's to place from here on, starting from where the game has it.
- (void)place:(VesperControl *)c {
    if (c.placed || ![c.kind isEqualToString:@"hotbar"]) return;
    CGRect bar = [self frameOf:c];
    c.placed = YES;
    c.size = 1;
    c.x = CGRectGetMidX(bar) / self.screen.width;
    c.y = CGRectGetMidY(bar) / self.screen.height;
}

#pragma mark the resize handle

- (void)showGrip {
    VesperControl *c = [self control:_selected];
    _hotbarArt.hidden = NO;
    for (VesperControl *o in _controls) if (o.placed) _hotbarArt.hidden = YES; // drawn in its new place
    _grip.hidden = !c || _sheet || (_dragMoved && !_resizing);
    if (!c) return;
    CGSize s = self.screen;
    CGRect f = [self frameOf:c];
    // At its corner nearest the middle of the screen, kept on the screen.
    CGFloat x = CGRectGetMidX(f) < s.width / 2 ? CGRectGetMaxX(f) + kGrip : CGRectGetMinX(f) - kGrip;
    CGFloat y = CGRectGetMidY(f) < s.height / 2 ? CGRectGetMaxY(f) + kGrip : CGRectGetMinY(f) - kGrip;
    _grip.center = CGPointMake(MIN(s.width - kGrip, MAX(kGrip, x)), MIN(s.height - kGrip, MAX(kGrip, y)));
}

// The handle dragged to p: the control's sides follow it, its middle stays.
- (void)resize:(VesperControl *)c to:(CGPoint)p {
    CGSize s = self.screen;
    CGFloat w = 2 * MAX(1, fabs(p.x - _dragOffset.x - c.x * s.width) - kGrip);
    CGFloat h = 2 * MAX(1, fabs(p.y - _dragOffset.y - c.y * s.height) - kGrip);
    CGFloat (^step)(CGFloat, CGFloat, CGFloat) = ^CGFloat(CGFloat v, CGFloat lo, CGFloat hi) { return MIN(hi, MAX(lo, round(v * 20) / 20)); };
    CGFloat base = VesperControlBase(c.kind) * self.unit;
    if (VesperControlStretches(c)) {
        c.w = step(w / (base * c.size), VesperControlMinStretch, VesperControlMaxStretch);
        c.h = step(h / (base * c.size), VesperControlMinStretch, VesperControlMaxStretch);
    } else if ([c.kind isEqualToString:@"hotbar"]) {
        c.size = step(w / VesperControlsHotbarRect(s, self.pixelScale).size.width, 0.4, 2.5);
    } else {
        c.size = step(MAX(w, h) / base, 0.4, 2.5);
    }
    [self show:c];
}

- (void)rebuild {
    for (VCEItem *item in _items.allValues) [item removeFromSuperview];
    [_items removeAllObjects];
    for (VesperControl *c in _controls) {
        VCEItem *item = [[VCEItem alloc] initWithControl:c];
        item.frame = [self frameOf:c];
        item.selected = [c.ident isEqualToString:_selected];
        _items[c.ident] = item;
        [_canvas insertSubview:item belowSubview:_toolbar];
    }
    if (_selected && !_items[_selected]) _selected = nil;
    [_canvas bringSubviewToFront:_grip];
    [self layoutTools];
    [self showInspector];
}

- (void)layoutTools {
    CGSize s = self.screen;
    CGFloat p = 3, x = 0, gap = 8, h = 12 * p;
    for (VCEButton *b in _toolbar.subviews) {
        if (b == _gestureButton) continue;
        CGFloat w = [b widthFor:p];
        b.frame = CGRectMake(x, 0, w, h);
        x += w + gap;
    }
    CGFloat width = MAX(x - gap, [_gestureButton widthFor:p]);
    _gestureButton.frame = CGRectMake(round((width - [_gestureButton widthFor:p]) / 2), h + gap, [_gestureButton widthFor:p], h);
    _toolbar.frame = CGRectMake(round((s.width - width) / 2), round(s.height / 2 - h / 2), width, 2 * h + gap);
    CGRect bar = VesperControlsHotbarRect(s, self.pixelScale);
    CGFloat tw = [_trash widthFor:p];
    _trash.frame = CGRectMake(round((s.width - tw) / 2), CGRectGetMinY(bar) - h - 30, tw, h); // above the hotbar's note
}

- (void)lightLines:(BOOL)x y:(BOOL)y {
    UIColor *dim = [UIColor colorWithWhite:1 alpha:0.18], *lit = [UIColor colorWithRed:1 green:0.9 blue:0.3 alpha:0.95];
    _lineX.backgroundColor = x ? lit : dim;
    _lineY.backgroundColor = y ? lit : dim;
}

- (VesperControl *)control:(NSString *)ident {
    for (VesperControl *c in _controls) if ([c.ident isEqualToString:ident]) return c;
    return nil;
}

- (void)changed {
    _isDefault = NO;
}

- (void)paintGestures {
    _gestureButton.title = _gestures ? @"tap + hold screen: on" : @"tap + hold screen: off";
    _gestureButton.style = _gestures ? VCEStyleOn : VCEStylePlain;
    _gestureButton.accessibilityLabel = @"Tap and hold the screen to attack and use";
    _gestureButton.accessibilityValue = _gestures ? @"On" : @"Off";
    [_gestureButton setNeedsDisplay];
}

- (void)toggleGestures {
    _gestures = !_gestures;
    _isDefault = NO; // something to save
    [self paintGestures];
    [self layoutTools];
}

#pragma mark sharing a layout

// Someone else's layout: a code (VCL1:...) or the file's text, copied from a message. Copy gives this
// layout's code (and the share sheet the file too); paste takes one in, to keep with Done.
- (void)showShare {
    __weak typeof(self) weak = self;
    UIAlertController *menu = [UIAlertController alertControllerWithTitle:@"Share this layout"
        message:@"Copy its code to send to a friend, or paste a code someone sent you (Done keeps it). Codes work on iPhone and Android."
        preferredStyle:UIAlertControllerStyleActionSheet];
    [menu addAction:[UIAlertAction actionWithTitle:@"Copy code" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *code = VesperControlsShareCode(weak.controls, weak.gestures);
        if (code) UIPasteboard.generalPasteboard.string = code;
        [weak tell:code ? @"Code copied" : @"Couldn't make a code" message:code ? @"Paste it in a message. Whoever gets it opens Edit touch controls, then share, then Paste code." : nil];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Share…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { [weak shareSheet]; }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Paste code" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [weak importText:UIPasteboard.generalPasteboard.string];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self present:menu];
}

- (void)shareSheet {
    NSString *code = VesperControlsShareCode(_controls, _gestures);
    NSString *file = [NSTemporaryDirectory() stringByAppendingPathComponent:@"vesper-controls.json"];
    [VesperControlsJSON(_controls, _gestures, YES) writeToFile:file atomically:YES];
    NSMutableArray *items = [NSMutableArray arrayWithObject:[NSURL fileURLWithPath:file]];
    if (code) [items insertObject:code atIndex:0];
    [self present:[[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil]];
}

// Takes in a layout from pasted text; YES if it was one.
- (BOOL)importText:(NSString *)text {
    NSData *data = text.length ? VesperControlsDecodeShare(text) : nil;
    BOOL gestures = YES;
    NSArray<VesperControl *> *controls = data ? VesperControlsParse(data, &gestures) : nil;
    if (!controls.count) {
        [self tell:@"No layout to paste" message:@"Copy a layout code first (it starts with VCL1:), then try again."];
        return NO;
    }
    _controls = [controls mutableCopy];
    _gestures = gestures;
    _isDefault = NO;
    _selected = nil;
    [self paintGestures];
    [self rebuild];
    [self layoutTools];
    [self tell:@"Layout pasted" message:[NSString stringWithFormat:@"%lu controls. Tap Done to keep it.", (unsigned long)controls.count]];
    return YES;
}

- (void)tell:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self present:alert];
}

// An action sheet or share sheet on an iPad points at the toolbar.
- (void)present:(UIViewController *)vc {
    vc.popoverPresentationController.sourceView = _toolbar;
    vc.popoverPresentationController.sourceRect = _toolbar.bounds;
    [self.presenter presentViewController:vc animated:YES completion:nil];
}

#pragma mark touches: select and drag

- (VesperControl *)controlAt:(CGPoint)p {
    for (VesperControl *c in _controls.reverseObjectEnumerator) {
        if ([c.kind isEqualToString:@"hotbar"]) continue;
        if (CGRectContainsPoint(CGRectInset([self frameOf:c], -6, -6), p)) return c;
    }
    for (VesperControl *c in _controls) { // the hotbar last: buttons near it come first
        if ([c.kind isEqualToString:@"hotbar"] && CGRectContainsPoint(CGRectInset([self frameOf:c], -2, -4), p)) return c;
    }
    return nil;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *t = touches.anyObject;
    if (_dragTouch || _sheet) return;
    CGPoint p = [t locationInView:_canvas];
    // The handle, but not where a finger is on the control itself: a small one can still be dragged.
    VesperControl *held = [self control:_selected];
    _resizing = held && !_grip.hidden && CGRectContainsPoint(CGRectInset(_grip.frame, -10, -10), p) && !CGRectContainsPoint([self frameOf:held], p);
    VesperControl *c = _resizing ? held : [self controlAt:p];
    if (!_resizing) [self select:c.ident];
    if (!c) { _resizing = NO; return; }
    _dragTouch = t;
    _dragStart = p;
    _dragMoved = NO;
    if (_resizing) {
        _dragOffset = CGPointMake(p.x - _grip.center.x, p.y - _grip.center.y);
        return;
    }
    CGRect f = [self frameOf:c];
    _dragOffset = CGPointMake(p.x - CGRectGetMidX(f), p.y - CGRectGetMidY(f));
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!_dragTouch || ![touches containsObject:_dragTouch]) return;
    VesperControl *c = [self control:_selected];
    if (!c) return;
    CGPoint p = [_dragTouch locationInView:_canvas];
    if (!_dragMoved && hypot(p.x - _dragStart.x, p.y - _dragStart.y) < 6) return;
    CGSize s = self.screen;
    BOOL hotbar = [c.kind isEqualToString:@"hotbar"];
    if (!_dragMoved) {
        _dragMoved = YES;
        _inspector.hidden = YES;
        _toolbar.hidden = YES;
        _trash.hidden = _resizing;
        // Above the hotbar's usual place; at the top while the hotbar itself is dragged from there.
        CGFloat ty = hotbar ? self.safe.top + 12 : CGRectGetMinY(VesperControlsHotbarRect(s, self.pixelScale)) - _trash.bounds.size.height - 30;
        _trash.center = CGPointMake(s.width / 2, ty + _trash.bounds.size.height / 2);
        [_canvas bringSubviewToFront:_trash];
        [self place:c];
        if (_resizing && hotbar) { // from where it shows: a bar this wide may sit further in than its saved place
            CGRect f = [self frameOf:c];
            c.x = CGRectGetMidX(f) / s.width;
            c.y = CGRectGetMidY(f) / s.height;
        }
    }
    if (_resizing) {
        [self resize:c to:p];
        [self changed];
        return;
    }
    BOOL overBin = CGRectContainsPoint(CGRectInset(_trash.frame, -16, -16), p);
    _trash.highlighted = overBin;
    CGRect f = [self frameOf:c];
    CGFloat hw = f.size.width / 2, hh = f.size.height / 2;
    CGFloat cx = MIN(s.width - hw, MAX(hw, p.x - _dragOffset.x)), cy = MIN(s.height - hh, MAX(hh, p.y - _dragOffset.y));
    BOOL snapX = fabs(cx - s.width / 2) < kSnap, snapY = fabs(cy - s.height / 2) < kSnap;
    if (snapX) cx = s.width / 2;
    if (snapY) cy = s.height / 2;
    [self lightLines:snapX y:snapY];
    c.x = cx / s.width;
    c.y = cy / s.height;
    [self show:c];
    _items[c.ident].alpha = overBin ? 0.35 : hotbar ? 1 : MAX(0.25, c.opacity);
    [self changed];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self endDrag:touches cancelled:NO]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self endDrag:touches cancelled:YES]; }

- (void)endDrag:(NSSet<UITouch *> *)touches cancelled:(BOOL)cancelled {
    if (!_dragTouch || ![touches containsObject:_dragTouch]) return;
    BOOL moved = _dragMoved;
    BOOL bin = moved && !cancelled && !_resizing && _trash.highlighted;
    _dragTouch = nil;
    _dragMoved = NO;
    _resizing = NO;
    _trash.hidden = YES;
    _trash.highlighted = NO;
    _toolbar.hidden = NO;
    [self lightLines:NO y:NO];
    if (bin) { [self removeSelected]; return; }
    VesperControl *c = [self control:_selected];
    if (c) _items[c.ident].alpha = [c.kind isEqualToString:@"hotbar"] ? 1 : MAX(0.25, c.opacity);
    [self showInspector];
}

- (void)select:(NSString *)ident {
    _selected = ident;
    for (NSString *key in _items) _items[key].selected = [key isEqualToString:ident];
    [self showInspector];
}

- (void)removeSelected {
    VesperControl *c = [self control:_selected];
    if (!c) return;
    [_controls removeObject:c];
    [_items[c.ident] removeFromSuperview];
    [_items removeObjectForKey:c.ident];
    _selected = nil;
    [self changed];
    [self showInspector];
    [[UIImpactFeedbackGenerator.alloc initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
}

#pragma mark the selected control's settings

- (void)showInspector {
    [_inspector removeFromSuperview];
    _inspector = nil;
    [self showGrip];
    if (_sheet) return;
    if (!_dragMoved) _toolbar.hidden = NO;
    VesperControl *c = [self control:_selected];
    if (!c) return;
    __weak typeof(self) weak = self;
    VCEPanel *panel = [VCEPanel new];
    // Two columns of sliders where there are four.
    BOOL stretch = VesperControlStretches(c);
    CGFloat pad = 14, width = stretch ? MIN(self.screen.width - 16, 580) : 330, y = pad, p = 3, column = stretch ? width / 2 : width;
    VCELabel *title = [VCELabel text:VesperControlName(c.kind) px:3];
    CGSize ts = title.fit;
    title.frame = CGRectMake(pad, y, ts.width, ts.height);
    [panel addSubview:title];
    y += ts.height + 10;

    BOOL hotbar = [c.kind isEqualToString:@"hotbar"];
    if (hotbar) {
        for (NSString *line in @[@"drag it to move it. hearts, food", @"and experience go with it."]) {
            VCELabel *l = [VCELabel text:line px:2];
            CGSize ls = l.fit;
            l.frame = CGRectMake(pad, y, ls.width, ls.height);
            [panel addSubview:l];
            y += ls.height + 4;
        }
        y += 6;
    }
    // The hotbar back to the game's place and size: once it was moved.
    VCEButton *back = !hotbar ? nil : [VCEButton title:@"put back" style:VCEStylePlain tap:^{
        VesperControl *cc = [weak control:weak.selected];
        cc.placed = NO;
        cc.size = 1;
        CGRect bar = [weak frameOf:cc];
        cc.x = CGRectGetMidX(bar) / weak.screen.width;
        cc.y = CGRectGetMidY(bar) / weak.screen.height;
        [weak show:cc];
        [weak changed];
        [weak showInspector];
    }];
    back.accessibilityLabel = @"Back to the game's place";
    back.enabled = c.placed;
    CGFloat (^stepped)(CGFloat) = ^CGFloat(CGFloat v) { return round(v * 20) / 20; };
    [self slider:@"size" panel:panel x:0 y:y width:column value:hotbar && !c.placed ? 1 : c.size min:0.4 max:2.5 pad:pad change:^(CGFloat v) {
        VesperControl *cc = [weak control:weak.selected];
        [weak place:cc];
        cc.size = stepped(v);
        back.enabled = cc.placed;
        [weak show:cc];
        [weak changed];
    }];
    if (!hotbar) {
        [self slider:@"opacity" panel:panel x:stretch ? column : 0 y:stretch ? y : y + 40 width:column value:c.opacity min:0.1 max:1 pad:pad change:^(CGFloat v) {
            VesperControl *cc = [weak control:weak.selected];
            cc.opacity = stepped(v);
            [weak show:cc];
            [weak changed];
        }];
        if (!stretch) y += 40;
    }
    y += 40;
    if (stretch) {
        [self slider:@"width" panel:panel x:0 y:y width:column value:c.w min:VesperControlMinStretch max:VesperControlMaxStretch pad:pad change:^(CGFloat v) {
            VesperControl *cc = [weak control:weak.selected];
            cc.w = stepped(v);
            [weak show:cc];
            [weak changed];
        }];
        [self slider:@"height" panel:panel x:column y:y width:column value:c.h min:VesperControlMinStretch max:VesperControlMaxStretch pad:pad change:^(CGFloat v) {
            VesperControl *cc = [weak control:weak.selected];
            cc.h = stepped(v);
            [weak show:cc];
            [weak changed];
        }];
        y += 40;
    }

    NSMutableArray<VCEButton *> *row = [NSMutableArray array];
    if (back) [row addObject:back];
    if (VesperControlToggles(c)) {
        [row addObject:[VCEButton title:c.toggle ? @"toggle" : @"hold" style:c.toggle ? VCEStyleOn : VCEStylePlain tap:^{
            VesperControl *cc = [weak control:weak.selected];
            cc.toggle = !cc.toggle;
            [weak changed];
            [weak showInspector];
        }]];
    }
    if (VesperControlLooks(c)) {
        // Whether a finger sliding on it turns the camera (off for aiming with another finger).
        VCEButton *look = [VCEButton title:c.look ? @"camera on" : @"camera off" style:c.look ? VCEStyleOn : VCEStylePlain tap:^{
            VesperControl *cc = [weak control:weak.selected];
            cc.look = !cc.look;
            [weak changed];
            [weak showInspector];
        }];
        look.accessibilityLabel = @"Sliding on this button turns the camera";
        look.accessibilityValue = c.look ? @"On" : @"Off";
        [row addObject:look];
    }
    if ([c.kind isEqualToString:@"slot"]) {
        // Which hotbar slot it shows: each tap the next, 1 to 9.
        [row addObject:[VCEButton title:[NSString stringWithFormat:@"slot %ld", (long)c.slot + 1] style:VCEStylePlain tap:^{
            VesperControl *cc = [weak control:weak.selected];
            cc.slot = (cc.slot + 1) % 9;
            [weak.items[cc.ident] refresh];
            [weak changed];
            [weak showInspector];
        }]];
    }
    if (VesperControlAssignable(c)) {
        NSString *key = VesperControlAssigned(c) ? c.action : VesperControlOwnKey(c.kind) ?: c.key;
        [row addObject:[VCEButton title:[@"key " stringByAppendingString:VesperControlKeyShort(key)] style:VCEStylePlain tap:^{ [weak showKeys]; }]];
    }
    if (VesperControlShowsText(c)) {
        [row addObject:[VCEButton title:@"label" style:VCEStylePlain tap:^{ [weak askLabel]; }]];
    }
    [row addObject:[VCEButton title:@"remove" style:VCEStyleDanger tap:^{ [weak removeSelected]; }]];
    [row addObject:[VCEButton title:@"ok" style:VCEStylePlain tap:^{ [weak select:nil]; }]];
    CGFloat x = pad;
    for (VCEButton *b in row) {
        CGFloat w = [b widthFor:p];
        if (x + w > width - pad && x > pad) { x = pad; y += 12 * p + 8; }
        b.frame = CGRectMake(x, y, w, 12 * p);
        [panel addSubview:b];
        x += w + 8;
    }
    y += 12 * p + pad;

    // Above the toolbar if the control is in the lower half of the screen, below it otherwise; the
    // other side if it doesn't fit there; and with no room on either, the toolbar steps aside (it
    // comes back with the selection gone) and the panel goes where it doesn't cover the control.
    CGSize s = self.screen;
    CGRect bar = _toolbar.frame;
    CGFloat above = CGRectGetMinY(bar) - 10 - y, below = CGRectGetMaxY(bar) + 10, top;
    BOOL fitsAbove = above >= 4, fitsBelow = below + y <= s.height - 4, wantAbove = c.y > 0.5 || hotbar;
    if (wantAbove ? fitsAbove : fitsBelow) top = wantAbove ? above : below;
    else if (wantAbove ? fitsBelow : fitsAbove) top = wantAbove ? below : above;
    else {
        _toolbar.hidden = YES;
        CGRect f = [self frameOf:c];
        top = (s.height - y) / 2;
        if (top < CGRectGetMaxY(f) + 8 && top + y > CGRectGetMinY(f) - 8) top = wantAbove ? CGRectGetMinY(f) - 8 - y : CGRectGetMaxY(f) + 8;
    }
    top = MIN(s.height - y - 4, MAX(4, top));
    panel.frame = CGRectMake(round((s.width - width) / 2), round(top), width, y);
    _inspector = panel;
    [_canvas addSubview:panel];
}

// A named slider with its percentage, 40 points high; change runs only when it is moved.
- (void)slider:(NSString *)name panel:(UIView *)panel x:(CGFloat)x y:(CGFloat)y width:(CGFloat)width value:(CGFloat)value
           min:(CGFloat)min max:(CGFloat)max pad:(CGFloat)pad change:(void (^)(CGFloat))change {
    VCELabel *label = [VCELabel text:name px:2];
    CGSize ls = label.fit;
    label.frame = CGRectMake(x + pad, y + 12, ls.width, ls.height);
    [panel addSubview:label];
    VCELabel *shown = [VCELabel text:@"" px:2];
    VCESlider *slider = [[VCESlider alloc] initWithFrame:CGRectMake(x + pad + 72, y, width - 2 * pad - 72 - 52, 36)];
    slider.minimum = min;
    slider.maximum = max;
    slider.value = value;
    slider.accessibilityLabel = name.capitalizedString;
    [panel addSubview:slider];
    void (^show)(CGFloat) = ^(CGFloat v) {
        NSString *text = [NSString stringWithFormat:@"%d%%", (int)round(round(v * 20) * 5)];
        shown.text = text;
        slider.accessibilityValue = text;
        CGSize ss = shown.fit;
        shown.frame = CGRectMake(x + width - pad - ss.width, y + 12, ss.width, ss.height);
    };
    show(value);
    [panel addSubview:shown];
    __weak VCESlider *weakSlider = slider;
    [slider addAction:[UIAction actionWithHandler:^(UIAction *a) { show(weakSlider.value); change(weakSlider.value); }] forControlEvents:UIControlEventValueChanged];
}

- (void)askLabel {
    VesperControl *c = [self control:_selected];
    if (!c) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Button label"
        message:@"Up to 6 letters, numbers or signs. Leave it empty to show the key." preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = c.label;
        field.placeholder = VesperControlKeyShort(VesperControlAssigned(c) ? c.action : c.key);
        field.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    __weak typeof(self) weak = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *text = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].uppercaseString;
        c.label = [text substringToIndex:MIN(6, text.length)];
        [weak.items[c.ident] refresh];
        [weak changed];
    }]];
    [self.presenter presentViewController:alert animated:YES completion:nil];
}

- (UIViewController *)presenter {
    UIViewController *vc = self.window.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

#pragma mark sheets: Add, keys

- (void)closeSheet {
    [_sheet removeFromSuperview];
    _sheet = nil;
    _toolbar.hidden = NO;
    [self showInspector];
}

// A panel over the middle of the screen with a title, a close button and a grid of tiles.
- (void)sheet:(NSString *)title tiles:(NSArray<VCETile *> *)tiles tile:(CGSize)tile {
    [self closeSheet];
    [_inspector removeFromSuperview];
    _inspector = nil;
    _toolbar.hidden = YES;
    _grip.hidden = YES;
    CGSize s = self.screen;
    UIEdgeInsets safe = self.safe;
    CGFloat w = MIN(s.width - MAX(safe.left, safe.right) * 2 - 24, 640), h = s.height - safe.top - safe.bottom - 24;
    VCEPanel *panel = [[VCEPanel alloc] initWithFrame:CGRectMake(round((s.width - w) / 2), round((s.height - h) / 2), w, h)];
    VCELabel *t = [VCELabel text:title px:3];
    CGSize ts = t.fit;
    t.frame = CGRectMake(16, 16, ts.width, ts.height);
    [panel addSubview:t];
    __weak typeof(self) weak = self;
    VCEButton *close = [VCEButton title:@"close" style:VCEStylePlain tap:^{ [weak closeSheet]; }];
    CGFloat cw = [close widthFor:3];
    close.frame = CGRectMake(w - cw - 10, 8, cw, 36);
    [panel addSubview:close];
    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:CGRectMake(8, 52, w - 16, h - 60)];
    scroll.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    NSInteger cols = MAX(1, (NSInteger)floor((w - 16) / tile.width));
    CGFloat cellW = (w - 16) / cols;
    for (NSUInteger i = 0; i < tiles.count; i++) {
        tiles[i].frame = CGRectMake((i % cols) * cellW, (i / cols) * tile.height, cellW, tile.height);
        [scroll addSubview:tiles[i]];
    }
    scroll.contentSize = CGSizeMake(w - 16, ceil((CGFloat)tiles.count / cols) * tile.height);
    [panel addSubview:scroll];
    _sheet = panel;
    _sheetScroll = scroll;
    [_canvas addSubview:panel];
}

- (void)showPalette {
    __weak typeof(self) weak = self;
    NSMutableArray<VCETile *> *tiles = [NSMutableArray array];
    for (NSString *kind in VesperControlKinds()) {
        CGImageRef art; CGFloat aspect = 1;
        if ([kind isEqualToString:@"joystick"]) art = VesperStickArt(NO);
        else if ([kind isEqualToString:@"hotbar"]) { art = VesperHotbarArt(); aspect = 182.0 / 22; }
        else if ([kind isEqualToString:@"key"]) art = VesperControlArt(nil, @"KEY", NO);
        else if ([kind isEqualToString:@"slot"]) art = VesperSlotArt(@"1", YES, NO);
        else art = VesperControlArt(VesperControlGlyph(kind), nil, NO);
        VCETile *tile = [[VCETile alloc] initWithArt:art aspect:aspect name:VesperControlName(kind) tap:^{ [weak add:kind]; }];
        BOOL taken = NO;
        if (VesperControlSingle(kind)) for (VesperControl *c in _controls) if ([c.kind isEqualToString:kind]) taken = YES;
        tile.enabled = !taken;
        tile.alpha = taken ? 0.3 : 1;
        [tiles addObject:tile];
    }
    [self sheet:@"add a control" tiles:tiles tile:CGSizeMake(112, 92)];
}

- (void)add:(NSString *)kind {
    CGSize s = self.screen;
    // Put in a free spot near the middle, above the toolbar: a little to one side for each one there.
    CGFloat x = 0.5, y = 0.32;
    for (int tries = 0; tries < 8; tries++) {
        BOOL clash = NO;
        for (VesperControl *c in _controls) if (fabs(c.x - x) * s.width < 30 && fabs(c.y - y) * s.height < 30) clash = YES;
        if (!clash) break;
        x += (tries % 2 ? -1 : 1) * (tries / 2 + 1) * 0.07;
    }
    VesperControl *c = [VesperControl kind:kind x:x y:y];
    if ([kind isEqualToString:@"slot"]) {
        // The first slot no button shows yet.
        NSMutableIndexSet *used = [NSMutableIndexSet indexSet];
        for (VesperControl *o in _controls) if ([o.kind isEqualToString:@"slot"]) [used addIndex:(NSUInteger)o.slot];
        for (NSInteger i = 0; i < 9; i++) if (![used containsIndex:(NSUInteger)i]) { c.slot = i; break; }
    }
    if ([kind isEqualToString:@"hotbar"]) {
        CGRect bar = VesperControlsHotbarRect(s, self.pixelScale);
        c.x = CGRectGetMidX(bar) / s.width;
        c.y = CGRectGetMidY(bar) / s.height;
    }
    [_controls addObject:c];
    [self changed];
    _selected = c.ident;
    [self closeSheet];
    [self rebuild];
    if ([kind isEqualToString:@"key"]) [self showKeys];
}

- (void)showKeys {
    __weak typeof(self) weak = self;
    VesperControl *c = [self control:_selected];
    NSMutableArray<VCETile *> *tiles = [NSMutableArray array];
    // A key button presses its key (or a mouse button instead); any other its own key or button, first here
    // with its picture, or another one instead.
    BOOL custom = [c.kind isEqualToString:@"key"];
    NSString *now = VesperControlAssigned(c) ? c.action : custom ? c.key : @"";
    void (^pick)(NSString *) = ^(NSString *key) {
        VesperControl *cc = [weak control:weak.selected];
        if (custom && ![key hasPrefix:@"mouse:"]) {
            cc.key = key;
            cc.action = nil;
        } else {
            cc.action = key.length ? key : nil;
        }
        if (!VesperControlToggles(cc)) cc.toggle = NO;
        [weak show:cc];
        [weak changed];
        [weak closeSheet];
    };
    if (!custom) {
        VCETile *own = [[VCETile alloc] initWithArt:VesperControlArt(VesperControlGlyph(c.kind), nil, !now.length) aspect:1 name:nil tap:^{ pick(@""); }];
        own.accessibilityLabel = [@"Its own: " stringByAppendingString:VesperControlName(c.kind)];
        [tiles addObject:own];
    }
    for (NSString *key in [VesperControlMouseNames() arrayByAddingObjectsFromArray:VesperControlKeyNames()]) {
        VCETile *tile = [[VCETile alloc] initWithArt:VesperControlArt(nil, VesperControlKeyShort(key), [key isEqualToString:now])
                                              aspect:1 name:nil tap:^{ pick(key); }];
        tile.accessibilityLabel = key;
        [tiles addObject:tile];
    }
    [self sheet:@"pick a key" tiles:tiles tile:CGSizeMake(60, 58)];
}

#pragma mark reset, done, cancel

- (void)reset {
    _selected = nil;
    [self loadDefault];
    [self rebuild];
}

- (void)close:(BOOL)save {
    if (save) VesperControlsSave(_isDefault && _gestures ? nil : _controls, _gestures);
    void (^done)(void) = self.onClose;
    self.onClose = nil;
    self.userInteractionEnabled = NO;
    [UIView animateWithDuration:0.15 animations:^{ self.alpha = 0; }];
    // Gone after the fade, by a run loop timer: in the game the main queue doesn't run (the game runs
    // its own run loop), and an animation's completion may not come in a window that isn't shown.
    [NSTimer scheduledTimerWithTimeInterval:0.16 repeats:NO block:^(NSTimer *t) {
        [self removeFromSuperview];
        if (done) done();
    }];
}

@end

#pragma mark - the screen for the Java tab

@implementation VesperControlsEditorController

- (instancetype)init {
    if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
    self.modalPresentationStyle = UIModalPresentationFullScreen;
    self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    return self;
}

- (void)loadView {
    VesperControlsEditor *editor = [[VesperControlsEditor alloc] initWithFrame:UIScreen.mainScreen.bounds overGame:NO];
    __weak typeof(self) weak = self;
    editor.onClose = ^{
        UIViewController *presenter = weak.presentingViewController;
        [weak dismissViewControllerAnimated:NO completion:^{
            // Back to the page the right way up.
            if (@available(iOS 16.0, *)) {
                [presenter setNeedsUpdateOfSupportedInterfaceOrientations];
                UIWindowScene *scene = presenter.view.window.windowScene;
                if (scene && UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone) {
                    [scene requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesIOS alloc]
                        initWithInterfaceOrientations:UIInterfaceOrientationMaskPortrait] errorHandler:nil];
                }
            }
        }];
    };
    self.view = editor;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (@available(iOS 16.0, *)) {
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
        UIWindowScene *scene = self.view.window.windowScene ?: self.presentingViewController.view.window.windowScene;
        [scene requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesIOS alloc]
            initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscape] errorHandler:nil];
    }
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation { return UIInterfaceOrientationLandscapeRight; }
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures { return UIRectEdgeAll; }

@end
