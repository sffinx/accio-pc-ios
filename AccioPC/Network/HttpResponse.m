//
//  HttpResponse.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/30/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "HttpResponse.h"
@implementation HttpResponse
@synthesize data, statusCode, statusMessage;
- (BOOL)isStatusOk { return self.statusCode == 200; }
@end
