import SwiftUI

/// Where something runs and in which copy of the project: the same two choices for a task and a terminal.
public struct DestinationPicker<Place: Hashable, Folder: Hashable>: View {
    public struct Choice<Value: Hashable> {
        let title: String
        let value: Value

        public init(_ title: String, _ value: Value) {
            self.title = title
            self.value = value
        }
    }

    private let placeTitle: String, folderTitle: String
    private let places: [Choice<Place>]
    private let folders: [[Choice<Folder>]]
    @Binding private var place: Place
    @Binding private var folder: Folder

    /// `folders` come in groups, with a divider between them.
    public init(_ placeTitle: String, places: [Choice<Place>], place: Binding<Place>,
                _ folderTitle: String, folders: [[Choice<Folder>]], folder: Binding<Folder>) {
        self.placeTitle = placeTitle
        self.places = places
        _place = place
        self.folderTitle = folderTitle
        self.folders = folders.filter { !$0.isEmpty }
        _folder = folder
    }

    public var body: some View {
        Picker(placeTitle, selection: $place) {
            ForEach(places, id: \.value) { Text($0.title).tag($0.value) }
        }
        Picker(folderTitle, selection: $folder) {
            ForEach(Array(folders.enumerated()), id: \.offset) { index, group in
                if index > 0 { Divider() }
                ForEach(group, id: \.value) { Text($0.title).tag($0.value) }
            }
        }
    }
}
