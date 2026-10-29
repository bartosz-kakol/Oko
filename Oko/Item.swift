//
//  Item.swift
//  Oko
//
//  Created by Bartosz Kąkol on 29/10/2026.
//

import Foundation
import SwiftData

@Model
final class Item {
    var timestamp: Date
    
    init(timestamp: Date) {
        self.timestamp = timestamp
    }
}
