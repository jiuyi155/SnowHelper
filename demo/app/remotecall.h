#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs the RemoteCall overlay demo against SpringBoard.
/// stage 0 = finding SpringBoard, 1 = session established (calls starting).
/// Returns 0 on success.
int rc_run(void (^ _Nullable progress)(NSInteger stage));

/// SnowHelper: install (action 0) or remove (action 1) the Stella-style
/// snowfall CAEmitterLayer on SpringBoard's home screen window.
int rc_run_snow(int action);

NS_ASSUME_NONNULL_END
