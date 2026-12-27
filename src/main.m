#import "krw.h"
#import "bridging_header.h"

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

static UIColor *NeonCyan(void)   { return [UIColor colorWithRed:0.13 green:0.83 blue:0.93 alpha:1]; }
static UIColor *NeonPurple(void) { return [UIColor colorWithRed:0.66 green:0.33 blue:0.97 alpha:1]; }
static UIColor *NeonPink(void)   { return [UIColor colorWithRed:0.96 green:0.45 blue:0.71 alpha:1]; }
static UIColor *Ink(void)        { return [UIColor colorWithRed:0.04 green:0.06 blue:0.12 alpha:1]; }
static UIColor *CardInk(void)    { return [UIColor colorWithRed:0.075 green:0.10 blue:0.19 alpha:0.94]; }

@interface SnowHelperCard : UIView
@end
@implementation SnowHelperCard
- (instancetype)init {
    if ((self = [super init])) {
        self.backgroundColor = CardInk();
        self.layer.cornerRadius = 26;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.borderWidth = 1.2;
        self.layer.borderColor = [NeonCyan() colorWithAlphaComponent:0.55].CGColor;
        self.layer.shadowColor = NeonCyan().CGColor;
        self.layer.shadowOpacity = 0.28;
        self.layer.shadowRadius = 18;
        self.layer.shadowOffset = CGSizeZero;
    }
    return self;
}
@end

@interface SnowHelperViewController : UIViewController
@property(nonatomic) CAGradientLayer *bg;
@property(nonatomic) UILabel *titleLabel;
@property(nonatomic) UILabel *subLabel;
@property(nonatomic) UILabel *tagLabel;
@property(nonatomic) SnowHelperCard *card;
@property(nonatomic) UISegmentedControl *colorSeg;
@property(nonatomic) UISlider *densitySlider;
@property(nonatomic) UISlider *speedSlider;
@property(nonatomic) UISlider *windSlider;
@property(nonatomic) UILabel *densityVal;
@property(nonatomic) UILabel *speedVal;
@property(nonatomic) UILabel *windVal;
@property(nonatomic) UISwitch *behindSwitch;
@property(nonatomic) UISwitch *dockSwitch;
@property(nonatomic) UILabel *rowDock;
@property(nonatomic) UILabel *rowDensity;
@property(nonatomic) UILabel *rowSpeed;
@property(nonatomic) UILabel *rowWind;
@property(nonatomic) UILabel *rowBehind;
@property(nonatomic) UIButton *applyButton;
@property(nonatomic) UIButton *stopButton;
@property(nonatomic) UILabel *status;
@property(nonatomic) BOOL running;
@end

@implementation SnowHelperViewController

- (UILabel *)label:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)w color:(UIColor *)color {
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectZero];
    l.text = text;
    l.textColor = color;
    l.font = [UIFont systemFontOfSize:size weight:w];
    l.backgroundColor = [UIColor clearColor];
    return l;
}

- (UIButton *)neonButton:(NSString *)title color:(UIColor *)color filled:(BOOL)filled {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:19 weight:UIFontWeightBold];
    b.layer.cornerRadius = 24;
    b.layer.cornerCurve = kCACornerCurveContinuous;
    if (filled) {
        b.backgroundColor = color;
        [b setTitleColor:Ink() forState:UIControlStateNormal];
        b.layer.shadowColor = color.CGColor;
        b.layer.shadowOpacity = 0.75;
        b.layer.shadowRadius = 16;
        b.layer.shadowOffset = CGSizeZero;
    } else {
        b.backgroundColor = [color colorWithAlphaComponent:0.10];
        [b setTitleColor:color forState:UIControlStateNormal];
        b.layer.borderWidth = 1.4;
        b.layer.borderColor = color.CGColor;
        b.layer.shadowColor = color.CGColor;
        b.layer.shadowOpacity = 0.35;
        b.layer.shadowRadius = 10;
        b.layer.shadowOffset = CGSizeZero;
    }
    return b;
}

- (UISlider *)sliderWithMin:(float)mn max:(float)mx value:(float)v {
    UISlider *s = [[UISlider alloc] initWithFrame:CGRectZero];
    s.minimumValue = mn;
    s.maximumValue = mx;
    s.value = v;
    s.minimumTrackTintColor = NeonCyan();
    s.maximumTrackTintColor = [UIColor colorWithWhite:1 alpha:0.14];
    s.thumbTintColor = [UIColor whiteColor];
    return s;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.bg = [CAGradientLayer layer];
    self.bg.colors = @[
        (id)[UIColor colorWithRed:0.02 green:0.03 blue:0.08 alpha:1].CGColor,
        (id)[UIColor colorWithRed:0.05 green:0.04 blue:0.16 alpha:1].CGColor,
        (id)[UIColor colorWithRed:0.02 green:0.05 blue:0.12 alpha:1].CGColor,
    ];
    self.bg.locations = @[@0.0, @0.55, @1.0];
    [self.view.layer insertSublayer:self.bg atIndex:0];

    self.titleLabel = [self label:@"SnowHelper" size:40 weight:UIFontWeightHeavy color:[UIColor whiteColor]];
    self.titleLabel.layer.shadowColor = NeonCyan().CGColor;
    self.titleLabel.layer.shadowOpacity = 0.95;
    self.titleLabel.layer.shadowRadius = 14;
    self.titleLabel.layer.shadowOffset = CGSizeZero;
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    [self.view addSubview:self.titleLabel];

    self.subLabel = [self label:@"by GitHub  @jiuyi155" size:15 weight:UIFontWeightSemibold
                          color:[NeonCyan() colorWithAlphaComponent:0.9]];
    self.subLabel.textAlignment = NSTextAlignmentCenter;
    [self.view addSubview:self.subLabel];

    self.tagLabel = [self label:@"❄  Stella-style real snow for your Home Screen" size:12 weight:UIFontWeightMedium
                          color:[UIColor colorWithWhite:1 alpha:0.55]];
    self.tagLabel.textAlignment = NSTextAlignmentCenter;
    [self.view addSubview:self.tagLabel];

    self.card = [[SnowHelperCard alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.card];

    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    float density = [ud objectForKey:@"snowDensity"] ? [ud floatForKey:@"snowDensity"] : 10.0f;
    float speed   = [ud objectForKey:@"snowSpeed"]   ? [ud floatForKey:@"snowSpeed"]   : 50.0f;
    float wind    = [ud objectForKey:@"snowWind"]    ? [ud floatForKey:@"snowWind"]    : 0.0f;
    NSInteger colorIdx = [ud objectForKey:@"snowColor"] ? [ud integerForKey:@"snowColor"] : 0;
    BOOL behind = [ud objectForKey:@"snowBehind"] ? [ud boolForKey:@"snowBehind"] : NO;

    self.colorSeg = [[UISegmentedControl alloc] initWithItems:@[@"❄ 纯白", @"🧊 冰蓝", @"🌸 樱粉", @"✨ 流金"]];
    self.colorSeg.selectedSegmentIndex = colorIdx;
    self.colorSeg.selectedSegmentTintColor = NeonCyan();
    self.colorSeg.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    [self.colorSeg setTitleTextAttributes:@{NSForegroundColorAttributeName:[UIColor whiteColor],
                                            NSFontAttributeName:[UIFont systemFontOfSize:12 weight:UIFontWeightSemibold]}
                                 forState:UIControlStateSelected];
    [self.colorSeg setTitleTextAttributes:@{NSForegroundColorAttributeName:[UIColor colorWithWhite:1 alpha:0.72],
                                            NSFontAttributeName:[UIFont systemFontOfSize:12 weight:UIFontWeightMedium]}
                                 forState:UIControlStateNormal];
    [self.card addSubview:self.colorSeg];

    self.rowDensity = [self label:@"密度" size:15 weight:UIFontWeightSemibold color:[UIColor whiteColor]];
    self.rowSpeed   = [self label:@"速度" size:15 weight:UIFontWeightSemibold color:[UIColor whiteColor]];
    self.rowWind    = [self label:@"风力" size:15 weight:UIFontWeightSemibold color:[UIColor whiteColor]];
    self.rowBehind  = [self label:@"雪在图标后方" size:15 weight:UIFontWeightSemibold color:[UIColor whiteColor]];
    self.rowDock    = [self label:@"Dock 栏下雪" size:15 weight:UIFontWeightSemibold color:[UIColor whiteColor]];
    self.densityVal = [self label:@"" size:13 weight:UIFontWeightBold color:NeonCyan()];
    self.speedVal   = [self label:@"" size:13 weight:UIFontWeightBold color:NeonCyan()];
    self.windVal    = [self label:@"" size:13 weight:UIFontWeightBold color:NeonCyan()];
    self.densityVal.textAlignment = NSTextAlignmentRight;
    self.speedVal.textAlignment = NSTextAlignmentRight;
    self.windVal.textAlignment = NSTextAlignmentRight;
    [self.card addSubview:self.rowDensity];
    [self.card addSubview:self.densityVal];
    [self.card addSubview:self.rowSpeed];
    [self.card addSubview:self.speedVal];
    [self.card addSubview:self.rowWind];
    [self.card addSubview:self.windVal];
    [self.card addSubview:self.rowBehind];
    [self.card addSubview:self.rowDock];

    self.densitySlider = [self sliderWithMin:1 max:60 value:density];
    self.speedSlider   = [self sliderWithMin:10 max:100 value:speed];
    self.windSlider    = [self sliderWithMin:-50 max:50 value:wind];
    [self.densitySlider addTarget:self action:@selector(syncLabels) forControlEvents:UIControlEventValueChanged];
    [self.speedSlider addTarget:self action:@selector(syncLabels) forControlEvents:UIControlEventValueChanged];
    [self.windSlider addTarget:self action:@selector(syncLabels) forControlEvents:UIControlEventValueChanged];
    [self.card addSubview:self.densitySlider];
    [self.card addSubview:self.speedSlider];
    [self.card addSubview:self.windSlider];
    [self syncLabels];

    self.behindSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    self.behindSwitch.onTintColor = NeonPurple();
    self.behindSwitch.on = behind;
    [self.card addSubview:self.behindSwitch];

    BOOL dockOn = [ud objectForKey:@"snowDock"] ? [ud boolForKey:@"snowDock"] : YES;
    self.dockSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    self.dockSwitch.onTintColor = NeonPurple();
    self.dockSwitch.on = dockOn;
    [self.card addSubview:self.dockSwitch];

    self.applyButton = [self neonButton:@"❄ 开始下雪 / 应用" color:NeonCyan() filled:YES];
    self.stopButton  = [self neonButton:@"停止下雪" color:NeonPink() filled:NO];
    [self.applyButton addTarget:self action:@selector(applySnow) forControlEvents:UIControlEventTouchUpInside];
    [self.stopButton addTarget:self action:@selector(stopSnow) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.applyButton];
    [self.view addSubview:self.stopButton];

    self.status = [self label:@"点击「开始下雪」，雪只出现在桌面，不挡触摸、进别的 App 自动消失。"
                          size:13 weight:UIFontWeightMedium
                         color:[UIColor colorWithWhite:1 alpha:0.62]];
    self.status.numberOfLines = 0;
    self.status.textAlignment = NSTextAlignmentCenter;
    [self.view addSubview:self.status];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat W = self.view.bounds.size.width;
    CGFloat H = self.view.bounds.size.height;
    CGFloat top = self.view.safeAreaInsets.top;
    CGFloat bottom = self.view.safeAreaInsets.bottom;
    self.bg.frame = self.view.bounds;

    CGFloat y = top + 8;
    self.titleLabel.frame = CGRectMake(0, y, W, 48); y += 46;
    self.subLabel.frame = CGRectMake(0, y, W, 20); y += 20;
    self.tagLabel.frame = CGRectMake(0, y, W, 16); y += 24;

    CGFloat margin = 16;
    CGFloat cw = W - margin * 2;
    CGFloat ch = 396;
    self.card.frame = CGRectMake(margin, y, cw, ch);

    CGFloat pad = 16;
    CGFloat innerW = cw - pad * 2;
    CGFloat cy = pad;
    self.colorSeg.frame = CGRectMake(pad, cy, innerW, 36); cy += 48;

    // density
    self.rowDensity.frame = CGRectMake(pad, cy, 80, 20);
    self.densityVal.frame = CGRectMake(pad, cy, innerW, 20);
    cy += 22;
    self.densitySlider.frame = CGRectMake(pad, cy, innerW, 30); cy += 44;
    // speed
    self.rowSpeed.frame = CGRectMake(pad, cy, 80, 20);
    self.speedVal.frame = CGRectMake(pad, cy, innerW, 20);
    cy += 22;
    self.speedSlider.frame = CGRectMake(pad, cy, innerW, 30); cy += 44;
    // wind
    self.rowWind.frame = CGRectMake(pad, cy, 80, 20);
    self.windVal.frame = CGRectMake(pad, cy, innerW, 20);
    cy += 22;
    self.windSlider.frame = CGRectMake(pad, cy, innerW, 30); cy += 46;
    // behind
    self.rowBehind.frame = CGRectMake(pad, cy, innerW - 70, 32);
    self.behindSwitch.frame = CGRectMake(cw - pad - 51, cy - 1, 51, 31);
    cy += 40;
    // dock
    self.rowDock.frame = CGRectMake(pad, cy, innerW - 70, 32);
    self.dockSwitch.frame = CGRectMake(cw - pad - 51, cy - 1, 51, 31);

    y += ch + 12;
    self.stopButton.frame = CGRectMake(margin, y, cw, 52);
    y += 52 + 10;
    self.applyButton.frame = CGRectMake(margin, y, cw, 58);
    y += 58 + 10;
    CGFloat sh = MAX(40, H - bottom - 8 - y);
    self.status.frame = CGRectMake(24, y, W - 48, sh);
}

- (void)syncLabels {
    self.densityVal.text = [NSString stringWithFormat:@"%.0f /s", self.densitySlider.value];
    self.speedVal.text   = [NSString stringWithFormat:@"%.0f", self.speedSlider.value];
    self.windVal.text    = [NSString stringWithFormat:@"%.0f", self.windSlider.value];
}

- (void)saveDefaults {
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    [ud setDouble:self.densitySlider.value forKey:@"snowDensity"];
    [ud setDouble:self.speedSlider.value forKey:@"snowSpeed"];
    [ud setDouble:self.windSlider.value forKey:@"snowWind"];
    [ud setInteger:self.colorSeg.selectedSegmentIndex forKey:@"snowColor"];
    [ud setBool:self.behindSwitch.isOn forKey:@"snowBehind"];
    [ud setBool:self.dockSwitch.isOn forKey:@"snowDock"];
    [ud synchronize];
}

- (void)setStatusText:(NSString *)text {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.status.text = text;
    });
}

- (void)setBusy:(BOOL)busy {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.running = busy;
        self.applyButton.enabled = !busy;
        self.stopButton.enabled = !busy;
        self.applyButton.alpha = busy ? 0.55 : 1.0;
    });
}

- (void)applySnow {
    if (self.running) return;
    [self saveDefaults];
    [self setBusy:YES];
    [self setStatusText:@"正在连接 SpringBoard 并布置雪花（约 30~60 秒，屏幕会短暂无响应）..."];
    RemoteCallSnow(0, ^(DemoPhase phase) {
        if (phase == DemoPhaseFailed) {
            [self setBusy:NO];
            [self setStatusText:@"失败了：查看 Documents/Demo.log（可能 ANE 抽风，重试或重启后再试）"];
        } else if (phase == DemoPhaseDone) {
            [self setBusy:NO];
            [self setStatusText:@"❄ 已下雪！回到桌面即可看到；改参数后再点「开始下雪 / 应用」即可热更新。"];
        } else {
            [self setStatusText:@"正在布置雪花..."];
        }
    });
}

- (void)stopSnow {
    if (self.running) return;
    [self setBusy:YES];
    [self setStatusText:@"正在停止下雪..."];
    RemoteCallSnow(1, ^(DemoPhase phase) {
        if (phase == DemoPhaseFailed) {
            [self setBusy:NO];
            [self setStatusText:@"停止失败：查看 Documents/Demo.log"];
        } else if (phase == DemoPhaseDone) {
            [self setBusy:NO];
            [self setStatusText:@"已停止下雪。"];
        } else {
            [self setStatusText:@"正在停止下雪..."];
        }
    });
}

@end

@interface SnowHelperSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic) UIWindow *window;
@end
@implementation SnowHelperSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)options {
    (void)session; (void)options;
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = [SnowHelperViewController new];
    [self.window makeKeyAndVisible];
}
@end

@interface SnowHelperAppDelegate : UIResponder <UIApplicationDelegate>
@end
@implementation SnowHelperAppDelegate
- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)options {
    (void)options;
    application.idleTimerDisabled = YES;
    return YES;
}
@end

int main(int argc, char *argv[])
{
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil,
            NSStringFromClass(SnowHelperAppDelegate.class));
    }
}
