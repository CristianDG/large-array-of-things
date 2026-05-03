package large_array_of_things

import "base:runtime"
import "base:intrinsics"
import "core:log"
import "core:reflect"

ID :: struct {
  index: u32,
  generation: u32
}

NIL_ID :: ID {}

Metadata :: struct {
  next_free_entity: ID,
  generation: u32,
  state: enum {
    FREE,
    MARKED_FOR_DELETION,
    ACTIVE,
  },
}

Store_Header :: struct {
  entity_metadata  : [dynamic]Metadata,
  next_entity_index: u32,
  first_free_entity: ID,
  last_free_entity : ID,
}

Store :: struct($Entity: typeid) {
  using header: Store_Header,
  entities: #soa[dynamic]Entity,

  get: proc(store: ^Store(Entity), id: ID)  -> (entity_ptr: #soa ^#soa[dynamic]Entity, ok: bool),
  add: proc(store: ^Store(Entity), entity: Entity) -> ID,

  id_is_valid:   proc(store: ^Store_Header, id: ID) -> bool,
  entity_exists: proc(store: ^Store_Header, id: ID) -> bool,
  get_index:     proc(store: ^Store_Header, id: ID) -> (index: u32, ok: bool),
  get_metadata:  proc(store: ^Store_Header, id: ID) -> (metadata: ^Metadata, ok: bool),

  delete:        proc(store: ^Store_Header, id: ID, mark := true),
  delete_marked: proc(store: ^Store_Header),
}

// TODO: add_or_error, try_add, add_or_grow
add :: proc(store: ^Store($Entity), entity: Entity) -> ID {

  assert(len(store.entity_metadata) == len(store.entities))

  if store.next_entity_index == 0 do store.next_entity_index = 1;

  index : u32

  if store.first_free_entity != NIL_ID {
    index = store.first_free_entity.index

    metadata := &store.entity_metadata[store.first_free_entity.index]
    store.first_free_entity = metadata.next_free_entity

    metadata.next_free_entity = NIL_ID
  }

  if index == 0 && int(store.next_entity_index) < len(store.entities) {
    index = store.next_entity_index
    store.next_entity_index += 1
  } else {

    next_len := int(f32(len(store.entities) + 1) * 1.2)

    resize(&store.entities,        next_len)
    resize(&store.entity_metadata, next_len)

    index = store.next_entity_index
    store.next_entity_index += 1
  }

  if index != 0 && int(index) < len(store.entities) {
    assert(store.entity_metadata[index].state == .FREE)

    store.entities[index] = entity

    store.entity_metadata[index].generation += 1
    store.entity_metadata[index].state = .ACTIVE

    return ID {
      index = index,
      generation =
        store.
        entity_metadata[index].
        generation
    };

  } else {
    log.error("could not insert entity: invalid index", index)
  }

  return NIL_ID

}

id_is_valid :: proc(store: ^Store_Header, id: ID) -> bool {
  return id.index != 0 && int(id.index) < len(store.entity_metadata)
}

entity_exists :: proc(store: ^Store_Header, id: ID) -> bool {
  is_valid_index := id_is_valid(store, id)
  is_same_genration := store.entity_metadata[id.index].generation == id.generation

  return is_valid_index && is_same_genration
}

get_index :: proc(store: ^Store_Header, id: ID) -> (index: u32, ok: bool) {
  entity_exists(store, id) or_return
  return id.index, true
}

get_metadata :: proc(store: ^Store_Header, id: ID) -> (metadata: ^Metadata, ok: bool) {
  entity_exists(store, id) or_return
  return &store.entity_metadata[id.index], true
}

delete :: proc(store: ^Store_Header, id: ID, mark := true) {
  if id_is_valid(store, id) {
    entity_metadata, _ := get_metadata(store, id)
    if entity_metadata.state == .ACTIVE {
      if mark {
        entity_metadata.state = .MARKED_FOR_DELETION
      } else {
        entity_metadata.state = .FREE
        if last, ok_last := get_metadata(store, store.last_free_entity); ok_last {
          last.next_free_entity = id
        }
        store.last_free_entity = id
      }
    }
  }
}

delete_marked :: proc(store: ^Store_Header) {
  for &metadata in store.entity_metadata do if
    metadata.state == .MARKED_FOR_DELETION do metadata.state = .FREE
}

get :: proc(store: ^Store($Entity), id: ID) -> (entity: #soa ^#soa[dynamic]Entity, ok: bool) {
  entity_index := get_index(store, id) or_return
  return &store.entities[entity_index], true
}

init :: proc($Entity: typeid) -> Store(Entity) {

  store := Store(Entity) {}

  base_store_size :: 16

  resize(&store.entities,        base_store_size)
  resize(&store.entity_metadata, base_store_size)

  store.get = proc(store: ^Store(Entity), id: ID) -> (entity_ptr: #soa ^#soa[dynamic]Entity, ok: bool) {
    return get(store, id)
  }

  store.add = proc(store: ^Store(Entity), entity: Entity) -> ID {
    return add(store, entity)
  }

  store.id_is_valid = id_is_valid
  store.entity_exists = entity_exists
  store.get_index =  get_index
  store.get_metadata = get_metadata
  store.delete = delete
  store.delete_marked = delete_marked

  {
    vtable_complete := true

    for field, i in reflect.struct_fields_zipped(Store(Entity)) {
      _variant, ok_variant := field.type.variant.(reflect.Type_Info_Procedure) 
      if ok_variant {
        field_value := reflect.struct_field_value(store, field)
        if reflect.is_nil(field_value) {
          log.errorf("Function not initialized: %v", field.name)

          vtable_complete = false
          break
        }
      }
    }

    assert(vtable_complete)
  }

  return store
}

Iterator :: struct($Entity: typeid) {
  store: ^Store(Entity),
  current_index: int,
  done: bool,

  current : proc(iterator: ^Iterator(Entity)) -> (entity_ptr: #soa ^#soa[dynamic]Entity, id: ID),
  advance : proc(iterator: ^Iterator(Entity)) -> bool,
}

iterator :: proc(store: ^Store($Entity)) -> Iterator(Entity) {
  return Iterator(Entity) {
    store = store,


    current = proc(iterator: ^Iterator(Entity)) -> (entity_ptr: #soa ^#soa[dynamic]Entity, id: ID) {
      // return &iterator.store.entities[iterator.current_index], ID { u32(iterator.current_index), iterator.store.entity_metadata[iterator.current_index].generation}

      index    := iterator.current_index
      store    := iterator.store
      metadata := store.entity_metadata

      generation := metadata[index].generation

      id = ID { u32(index), generation }

      ok: bool
      entity_ptr, ok = get(store, id)
      if !ok {
        return nil, NIL_ID
      } else {
        return entity_ptr, id
      }
    },

    advance = proc(iterator: ^Iterator(Entity)) -> bool {
      metadata := iterator.store.entity_metadata
      store_len := len(metadata)
      i := iterator.current_index + 1

      for ; i < store_len; i+=1 {
        if metadata[i].state == .ACTIVE {
          break
        }
      }
      iterator.current_index = i

      if iterator.current_index >= store_len {
        iterator.done = true
      }

      return !iterator.done
    },
  }
}

