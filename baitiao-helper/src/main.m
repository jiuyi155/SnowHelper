#import "krw.h"
#import "bridging_header.h"

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

// 白条助手 (BaitiaoHelper) — author: GitHub @jiuyi155
// Standalone home-indicator （小白条） hider. Reuses the Terminus KRW +
// RemoteCall engine from SnowHelper, but ships as its own app and only
// touches SBHomeGrabberView in SpringBoard.
//
// UI: deep-space gradient + glow orbs, a glass card holding a live phone
// mockup whose home-indicator pill fades out/in with the real state,
// gradient primary action, glass secondary action, and a tappable
// author pill (github.com/jiuyi155) in the footer.

static UIColor *BTColor(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    return [UIColor colorWithRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:a];
}

@interface BaitiaoViewController : UIViewController
@property(nonatomic) CAGradientLayer *bgGradient;
@property(nonatomic) UIView *glowA;
@property(nonatomic) UIView *glowB;
@property(nonatomic) UIView *badge;
@property(nonatomic) UILabel *badgeLabel;
@property(nonatomic) UILabel *titleLabel;
@property(nonatomic) UILabel *subLabel;
@property(nonatomic) UIView *card;
@property(nonatomic) UIView *phone;
@property(nonatomic) CAGradientLayer *phoneGradient;
@property(nonatomic) UIView *phoneNotch;
@property(nonatomic) UIView *previewBar;
@property(nonatomic) UIImageView *previewCorn;
@property(nonatomic) UILabel *previewCaption;
@property(nonatomic) UIView *stateDot;
@property(nonatomic) UILabel *stateLabel;
@property(nonatomic) UIButton *cornButton;
@property(nonatomic) CAGradientLayer *cornGradient;
@property(nonatomic) UIButton *hideButton;
@property(nonatomic) UIButton *restoreButton;
@property(nonatomic) UIView *statusCard;
@property(nonatomic) UIImageView *statusIcon;
@property(nonatomic) UILabel *status;
@property(nonatomic) UIButton *authorButton;
@property(nonatomic) UIActivityIndicatorView *spinner;
@property(nonatomic) BOOL running;
@property(nonatomic) NSInteger barState;  // 0 hidden, 1 restored, 2 corn
@end

@implementation BaitiaoViewController

- (UILabel *)label:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)w
             color:(UIColor *)color {
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectZero];
    l.text = text;
    l.textColor = color;
    l.font = [UIFont systemFontOfSize:size weight:w];
    l.backgroundColor = [UIColor clearColor];
    l.textAlignment = NSTextAlignmentCenter;
    return l;
}

- (UIView *)glassViewRadius:(CGFloat)radius fill:(CGFloat)fillAlpha
                     border:(CGFloat)borderAlpha {
    UIView *v = [[UIView alloc] initWithFrame:CGRectZero];
    v.backgroundColor = [UIColor colorWithWhite:1 alpha:fillAlpha];
    v.layer.cornerRadius = radius;
    v.layer.cornerCurve = kCACornerCurveContinuous;
    v.layer.borderWidth = 1;
    v.layer.borderColor = [UIColor colorWithWhite:1 alpha:borderAlpha].CGColor;
    v.layer.shadowColor = [UIColor blackColor].CGColor;
    v.layer.shadowOpacity = 0.35;
    v.layer.shadowRadius = 24;
    v.layer.shadowOffset = CGSizeMake(0, 12);
    return v;
}

- (void)styleButton:(UIButton *)b symbol:(NSString *)symbol title:(NSString *)title
          titleColor:(UIColor *)titleColor {
    UIImageSymbolConfiguration *cfg =
        [UIImageSymbolConfiguration configurationWithPointSize:17
                                                        weight:UIImageSymbolWeightBold];
    UIImage *icon = [UIImage systemImageNamed:symbol withConfiguration:cfg];
    [b setImage:icon forState:UIControlStateNormal];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:titleColor forState:UIControlStateNormal];
    b.tintColor = titleColor;
    b.titleLabel.font = [UIFont systemFontOfSize:19 weight:UIFontWeightBold];
    b.imageEdgeInsets = UIEdgeInsetsMake(0, -6, 0, 6);
    b.titleEdgeInsets = UIEdgeInsetsMake(0, 6, 0, -6);
    b.layer.cornerRadius = 20;
    b.layer.cornerCurve = kCACornerCurveContinuous;
    b.clipsToBounds = YES;
    [b addTarget:self action:@selector(buttonDown:)
        forControlEvents:UIControlEventTouchDown];
    [b addTarget:self action:@selector(buttonUp:)
        forControlEvents:UIControlEventTouchUpInside |
                         UIControlEventTouchUpOutside |
                         UIControlEventTouchCancel];
}

- (void)buttonDown:(UIButton *)b {
    [UIView animateWithDuration:0.16 delay:0
                        options:UIViewAnimationOptionCurveEaseOut
                     animations:^{ b.transform = CGAffineTransformMakeScale(0.97, 0.97); }
                     completion:nil];
}

- (void)buttonUp:(UIButton *)b {
    [UIView animateWithDuration:0.28 delay:0
         usingSpringWithDamping:0.55 initialSpringVelocity:0.6
                        options:UIViewAnimationOptionCurveEaseOut
                     animations:^{ b.transform = CGAffineTransformIdentity; }
                     completion:nil];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = BTColor(7, 10, 24, 1);

    // Background: vertical deep-space gradient + two soft glow orbs.
    self.bgGradient = [CAGradientLayer layer];
    self.bgGradient.colors = @[
        (id)BTColor(10, 14, 38, 1).CGColor,
        (id)BTColor(24, 18, 64, 1).CGColor,
        (id)BTColor(6, 32, 48, 1).CGColor,
    ];
    self.bgGradient.locations = @[@0.0, @0.55, @1.0];
    self.bgGradient.startPoint = CGPointMake(0.15, 0);
    self.bgGradient.endPoint = CGPointMake(0.85, 1);
    [self.view.layer addSublayer:self.bgGradient];

    self.glowA = [[UIView alloc] initWithFrame:CGRectZero];
    self.glowA.backgroundColor = BTColor(99, 91, 255, 0.20);
    self.glowA.layer.cornerRadius = 150;
    self.glowA.layer.shadowColor = BTColor(99, 91, 255, 1).CGColor;
    self.glowA.layer.shadowOpacity = 0.9;
    self.glowA.layer.shadowRadius = 90;
    self.glowA.layer.shadowOffset = CGSizeZero;
    [self.view addSubview:self.glowA];

    self.glowB = [[UIView alloc] initWithFrame:CGRectZero];
    self.glowB.backgroundColor = BTColor(0, 205, 225, 0.14);
    self.glowB.layer.cornerRadius = 130;
    self.glowB.layer.shadowColor = BTColor(0, 205, 225, 1).CGColor;
    self.glowB.layer.shadowOpacity = 0.9;
    self.glowB.layer.shadowRadius = 90;
    self.glowB.layer.shadowOffset = CGSizeZero;
    [self.view addSubview:self.glowB];

    // Top badge pill.
    self.badge = [self glassViewRadius:15 fill:0.10 border:0.22];
    self.badge.layer.shadowOpacity = 0;
    [self.view addSubview:self.badge];
    self.badgeLabel = [self label:@"HOME INDICATOR · 小白条" size:11
                           weight:UIFontWeightBold
                            color:BTColor(165, 200, 255, 1)];
    [self.badge addSubview:self.badgeLabel];

    self.titleLabel = [self label:@"白条助手" size:44
                           weight:UIFontWeightHeavy
                            color:[UIColor whiteColor]];
    self.titleLabel.layer.shadowColor = BTColor(99, 91, 255, 1).CGColor;
    self.titleLabel.layer.shadowOpacity = 0.55;
    self.titleLabel.layer.shadowRadius = 18;
    self.titleLabel.layer.shadowOffset = CGSizeMake(0, 4);
    [self.view addSubview:self.titleLabel];

    self.subLabel = [self label:@"隐藏底部小白条 · 还你完整屏幕" size:15
                         weight:UIFontWeightMedium
                          color:[UIColor colorWithWhite:1 alpha:0.68]];
    [self.view addSubview:self.subLabel];

    // Glass card with phone mockup + live preview pill.
    self.card = [self glassViewRadius:32 fill:0.08 border:0.16];
    [self.view addSubview:self.card];

    self.phone = [[UIView alloc] initWithFrame:CGRectZero];
    self.phone.backgroundColor = BTColor(12, 16, 36, 1);
    self.phone.layer.cornerRadius = 30;
    self.phone.layer.cornerCurve = kCACornerCurveContinuous;
    self.phone.layer.borderWidth = 2.5;
    self.phone.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.38].CGColor;
    self.phone.clipsToBounds = YES;
    self.phone.layer.shadowColor = [UIColor blackColor].CGColor;
    self.phone.layer.shadowOpacity = 0.5;
    self.phone.layer.shadowRadius = 20;
    self.phone.layer.shadowOffset = CGSizeMake(0, 10);
    [self.card addSubview:self.phone];

    self.phoneGradient = [CAGradientLayer layer];
    self.phoneGradient.colors = @[
        (id)BTColor(64, 64, 190, 1).CGColor,
        (id)BTColor(20, 110, 170, 1).CGColor,
        (id)BTColor(10, 190, 200, 1).CGColor,
    ];
    self.phoneGradient.startPoint = CGPointMake(0, 0);
    self.phoneGradient.endPoint = CGPointMake(1, 1);
    [self.phone.layer addSublayer:self.phoneGradient];

    self.phoneNotch = [[UIView alloc] initWithFrame:CGRectZero];
    self.phoneNotch.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
    self.phoneNotch.layer.cornerRadius = 7;
    [self.phone addSubview:self.phoneNotch];

    self.previewCaption = [self label:@"预览" size:11 weight:UIFontWeightSemibold
                                color:[UIColor colorWithWhite:1 alpha:0.75]];
    [self.phone addSubview:self.previewCaption];

    self.previewBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.previewBar.backgroundColor = [UIColor whiteColor];
    self.previewBar.layer.cornerRadius = 3;
    self.previewBar.layer.shadowColor = [UIColor whiteColor].CGColor;
    self.previewBar.layer.shadowOpacity = 0.8;
    self.previewBar.layer.shadowRadius = 6;
    self.previewBar.layer.shadowOffset = CGSizeZero;
    [self.phone addSubview:self.previewBar];

    self.previewCorn = [[UIImageView alloc]
        initWithImage:[UIImage imageNamed:@"cornbar.png"]];
    self.previewCorn.contentMode = UIViewContentModeScaleAspectFit;
    self.previewCorn.alpha = 0.0;
    [self.phone addSubview:self.previewCorn];

    self.stateDot = [[UIView alloc] initWithFrame:CGRectZero];
    self.stateDot.backgroundColor = BTColor(255, 196, 0, 1);
    self.stateDot.layer.cornerRadius = 4.5;
    self.stateDot.layer.shadowColor = BTColor(255, 196, 0, 1).CGColor;
    self.stateDot.layer.shadowOpacity = 0.9;
    self.stateDot.layer.shadowRadius = 6;
    self.stateDot.layer.shadowOffset = CGSizeZero;
    [self.card addSubview:self.stateDot];

    self.stateLabel = [self label:@"尚未操作" size:14 weight:UIFontWeightSemibold
                            color:[UIColor colorWithWhite:1 alpha:0.85]];
    self.stateLabel.textAlignment = NSTextAlignmentLeft;
    [self.card addSubview:self.stateLabel];

    self.spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.spinner.color = [UIColor whiteColor];
    self.spinner.hidesWhenStopped = YES;
    [self.card addSubview:self.spinner];

    // Primary action: corn gradient — replace the pill with a corn cob.
    self.cornButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.cornGradient = [CAGradientLayer layer];
    self.cornGradient.colors = @[
        (id)BTColor(255, 204, 0, 1).CGColor,
        (id)BTColor(255, 149, 0, 1).CGColor,
        (id)BTColor(52, 199, 89, 1).CGColor,
    ];
    self.cornGradient.startPoint = CGPointMake(0, 0.5);
    self.cornGradient.endPoint = CGPointMake(1, 0.5);
    [self.cornButton.layer insertSublayer:self.cornGradient atIndex:0];
    [self styleButton:self.cornButton symbol:@"leaf.fill"
                title:@"换成玉米条" titleColor:[UIColor whiteColor]];
    self.cornButton.layer.shadowColor = BTColor(255, 170, 0, 1).CGColor;
    self.cornButton.layer.shadowOpacity = 0.55;
    self.cornButton.layer.shadowRadius = 18;
    self.cornButton.layer.shadowOffset = CGSizeMake(0, 8);
    self.cornButton.clipsToBounds = NO;
    self.cornGradient.cornerRadius = 20;
    self.cornGradient.masksToBounds = YES;
    [self.cornButton addTarget:self action:@selector(cornBar)
              forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.cornButton];

    // Secondary action: glass.
    self.hideButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.hideButton.backgroundColor = [UIColor colorWithWhite:1 alpha:0.10];
    self.hideButton.layer.borderWidth = 1;
    self.hideButton.layer.borderColor =
        [UIColor colorWithWhite:1 alpha:0.28].CGColor;
    [self styleButton:self.hideButton symbol:@"eye.slash.fill"
                title:@"隐藏小白条" titleColor:[UIColor whiteColor]];
    [self.hideButton addTarget:self action:@selector(hideBar)
              forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.hideButton];

    // Secondary action: glass.
    self.restoreButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.restoreButton.backgroundColor = [UIColor colorWithWhite:1 alpha:0.10];
    self.restoreButton.layer.borderWidth = 1;
    self.restoreButton.layer.borderColor =
        [UIColor colorWithWhite:1 alpha:0.28].CGColor;
    [self styleButton:self.restoreButton symbol:@"eye.fill"
                title:@"恢复小白条" titleColor:[UIColor whiteColor]];
    [self.restoreButton addTarget:self action:@selector(restoreBar)
                 forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.restoreButton];

    // Status / tips card.
    self.statusCard = [self glassViewRadius:20 fill:0.06 border:0.12];
    self.statusCard.layer.shadowOpacity = 0.18;
    [self.view addSubview:self.statusCard];

    UIImageSymbolConfiguration *infoCfg =
        [UIImageSymbolConfiguration configurationWithPointSize:14
                                                        weight:UIImageSymbolWeightSemibold];
    self.statusIcon = [[UIImageView alloc]
        initWithImage:[UIImage systemImageNamed:@"info.circle.fill"
                              withConfiguration:infoCfg]];
    self.statusIcon.tintColor = BTColor(120, 200, 255, 1);
    self.statusIcon.contentMode = UIViewContentModeScaleAspectFit;
    [self.statusCard addSubview:self.statusIcon];

    self.status = [self label:@"点「换成玉米条」即可。锁屏不用重新套用；"
                               "respring 或重启后需要再点一次。\n"
                               "首次运行需联网下载对应版本的 kernelcache。"
                           size:13 weight:UIFontWeightMedium
                          color:[UIColor colorWithWhite:1 alpha:0.66]];
    self.status.numberOfLines = 0;
    self.status.textAlignment = NSTextAlignmentLeft;
    [self.statusCard addSubview:self.status];

    // Author footer pill — tappable, opens the author's GitHub.
    self.authorButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.authorButton.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    self.authorButton.layer.cornerRadius = 19;
    self.authorButton.layer.cornerCurve = kCACornerCurveContinuous;
    self.authorButton.layer.borderWidth = 1;
    self.authorButton.layer.borderColor =
        [UIColor colorWithWhite:1 alpha:0.20].CGColor;
    [self styleButton:self.authorButton symbol:@"person.crop.circle.fill"
                title:@"作者  GitHub @jiuyi155"
           titleColor:[UIColor colorWithWhite:1 alpha:0.88]];
    self.authorButton.titleLabel.font =
        [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    self.authorButton.layer.cornerRadius = 19;
    [self.authorButton addTarget:self action:@selector(openAuthor)
                forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.authorButton];

    self.barState = 1;
    [self animatePreviewBar];
}

- (void)openAuthor {
    NSURL *url = [NSURL URLWithString:@"https://github.com/jiuyi155"];
    [[UIApplication sharedApplication] openURL:url options:@{}
                             completionHandler:nil];
}

// Gentle breathing glow on the preview pill while it is visible.
- (void)animatePreviewBar {
    [self.previewBar.layer removeAnimationForKey:@"breathe"];
    if (self.barState != 1) return;
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"shadowOpacity"];
    a.fromValue = @0.35;
    a.toValue = @0.95;
    a.duration = 1.4;
    a.autoreverses = YES;
    a.repeatCount = HUGE_VALF;
    a.timingFunction =
        [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [self.previewBar.layer addAnimation:a forKey:@"breathe"];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat W = self.view.bounds.size.width;
    CGFloat H = self.view.bounds.size.height;
    CGFloat top = self.view.safeAreaInsets.top;
    CGFloat bottom = self.view.safeAreaInsets.bottom;
    CGFloat margin = 22;
    CGFloat cw = W - margin * 2;
    BOOL compact = H < 700;

    self.bgGradient.frame = self.view.bounds;
    self.glowA.frame = CGRectMake(-110, -90, 300, 300);
    self.glowB.frame = CGRectMake(W - 180, H - 260, 260, 260);

    CGFloat y = top + (compact ? 10 : 26);

    CGFloat badgeW = 196;
    self.badge.frame = CGRectMake((W - badgeW) / 2, y, badgeW, 30);
    self.badgeLabel.frame = self.badge.bounds;
    y += 30 + (compact ? 12 : 20);

    self.titleLabel.frame = CGRectMake(0, y, W, 56); y += 58;
    self.subLabel.frame = CGRectMake(0, y, W, 22); y += 22 + (compact ? 16 : 26);

    // Card: phone mockup on top, state row underneath.
    CGFloat phoneH = compact ? 190 : 236;
    CGFloat phoneW = phoneH * 0.52;
    CGFloat cardH = phoneH + 64;
    self.card.frame = CGRectMake(margin, y, cw, cardH);
    self.phone.frame = CGRectMake((cw - phoneW) / 2, 20, phoneW, phoneH);
    self.phoneGradient.frame = self.phone.bounds;
    self.phoneNotch.frame = CGRectMake((phoneW - 44) / 2, 10, 44, 14);
    self.previewCaption.frame = CGRectMake(0, phoneH / 2 - 12, phoneW, 20);
    CGFloat barW = phoneW * 0.42;
    self.previewBar.frame =
        CGRectMake((phoneW - barW) / 2, phoneH - 18, barW, 5.5);
    CGFloat cornW = phoneW * 0.72;
    CGFloat cornH = cornW * 113.0 / 720.0;
    self.previewCorn.frame =
        CGRectMake((phoneW - cornW) / 2, phoneH - 15 - cornH / 2, cornW, cornH);

    CGFloat stateY = 20 + phoneH + 14;
    CGFloat stateW = 150;
    self.stateDot.frame = CGRectMake((cw - stateW) / 2, stateY + 5, 9, 9);
    self.stateLabel.frame =
        CGRectMake((cw - stateW) / 2 + 17, stateY, stateW - 17, 20);
    self.spinner.center = CGPointMake(cw / 2, 20 + phoneH / 2);
    y += cardH + (compact ? 16 : 22);

    self.cornButton.frame = CGRectMake(margin, y, cw, 60);
    self.cornGradient.frame = self.cornButton.bounds;
    y += 60 + 12;
    CGFloat halfW = (cw - 12) / 2;
    self.hideButton.frame = CGRectMake(margin, y, halfW, 54);
    self.restoreButton.frame = CGRectMake(margin + halfW + 12, y, halfW, 54);
    y += 54 + (compact ? 14 : 18);

    CGFloat statusH = 74;
    self.statusCard.frame = CGRectMake(margin, y, cw, statusH);
    self.statusIcon.frame = CGRectMake(16, 16, 20, 20);
    self.status.frame = CGRectMake(44, 10, cw - 60, statusH - 20);
    y += statusH;

    // Author pill pinned above the bottom safe area when space allows.
    CGFloat authorW = 238;
    CGFloat authorY = MAX(y + 16, H - bottom - 54);
    self.authorButton.frame =
        CGRectMake((W - authorW) / 2, authorY, authorW, 38);
}

- (void)setStateText:(NSString *)text color:(UIColor *)color {
    self.stateLabel.text = text;
    self.stateDot.backgroundColor = color;
    self.stateDot.layer.shadowColor = color.CGColor;
}

- (void)setStatusText:(NSString *)text {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.status.text = text;
    });
}

- (void)setBusy:(BOOL)busy {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.running = busy;
        self.cornButton.enabled = !busy;
        self.hideButton.enabled = !busy;
        self.restoreButton.enabled = !busy;
        [UIView animateWithDuration:0.25 animations:^{
            self.cornButton.alpha = busy ? 0.55 : 1.0;
            self.hideButton.alpha = busy ? 0.55 : 1.0;
            self.restoreButton.alpha = busy ? 0.55 : 1.0;
        }];
        if (busy) {
            [self.spinner startAnimating];
            [self setStateText:@"处理中…" color:BTColor(0, 199, 255, 1)];
        } else {
            [self.spinner stopAnimating];
        }
    });
}

// Reflect the real state in the mockup: pill / nothing / corn cob.
- (void)applyState:(NSInteger)state {
    self.barState = state;
    [UIView animateWithDuration:0.55 delay:0
         usingSpringWithDamping:0.8 initialSpringVelocity:0.4
                        options:UIViewAnimationOptionCurveEaseInOut
                     animations:^{
        self.previewBar.alpha = state == 1 ? 1.0 : 0.0;
        self.previewBar.transform =
            state == 1 ? CGAffineTransformIdentity
                       : CGAffineTransformMakeScale(0.4, 1);
        self.previewCorn.alpha = state == 2 ? 1.0 : 0.0;
        self.previewCorn.transform =
            state == 2 ? CGAffineTransformIdentity
                       : CGAffineTransformMakeScale(0.6, 0.6);
    } completion:^(BOOL finished) {
        (void)finished;
        [self animatePreviewBar];
    }];
    if (state == 0) {
        [self setStateText:@"小白条已隐藏" color:BTColor(48, 209, 88, 1)];
    } else if (state == 2) {
        [self setStateText:@"玉米条已上岗" color:BTColor(255, 204, 0, 1)];
    } else {
        [self setStateText:@"小白条已恢复" color:BTColor(255, 196, 0, 1)];
    }
}

- (void)runAction:(NSInteger)action {
    if (self.running) return;
    UIImpactFeedbackGenerator *tap =
        [[UIImpactFeedbackGenerator alloc]
            initWithStyle:UIImpactFeedbackStyleMedium];
    [tap impactOccurred];
    [self setBusy:YES];
    [self setStatusText:@"正在连接 SpringBoard（约 30~60 秒，屏幕会短暂无响应）..."];
    RemoteCallBaitiao(action, ^(DemoPhase phase) {
        if (phase == DemoPhaseFailed) {
            [self setBusy:NO];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self setStateText:@"操作失败" color:BTColor(255, 69, 58, 1)];
                UINotificationFeedbackGenerator *fb =
                    [UINotificationFeedbackGenerator new];
                [fb notificationOccurred:UINotificationFeedbackTypeError];
            });
            [self setStatusText:@"失败了：查看 Documents/Demo.log"
                                 "（可能 ANE 抽风，重试或重启后再试）"];
        } else if (phase == DemoPhaseDone) {
            [self setBusy:NO];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self applyState:action];
                UINotificationFeedbackGenerator *fb =
                    [UINotificationFeedbackGenerator new];
                [fb notificationOccurred:UINotificationFeedbackTypeSuccess];
            });
            [self setStatusText:action == 0
                ? @"小白条已隐藏。锁屏不用重新套用；respring/重启后需要再点一次。"
                : action == 2
                ? @"玉米条已换上。锁屏不用重新套用；respring/重启后需要再点一次。"
                : @"小白条已恢复。"];
        }
    });
}

- (void)hideBar { [self runAction:0]; }
- (void)restoreBar { [self runAction:1]; }
- (void)cornBar { [self runAction:2]; }

@end

@interface BaitiaoSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic) UIWindow *window;
@end
@implementation BaitiaoSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)options {
    (void)session; (void)options;
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = [BaitiaoViewController new];
    [self.window makeKeyAndVisible];
}
@end

@interface BaitiaoAppDelegate : UIResponder <UIApplicationDelegate>
@end
@implementation BaitiaoAppDelegate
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
            NSStringFromClass(BaitiaoAppDelegate.class));
    }
}
